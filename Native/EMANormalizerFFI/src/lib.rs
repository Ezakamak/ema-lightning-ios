// SPDX-License-Identifier: Apache-2.0
//! Bounded C ABI over normalizer-tr for EMA Lightning's native (non-WASM) engine.
//!
//! Mirrors the documented C ABI of the bundled `normalizer.wasm` (ozcancelik/ema-lightning-web,
//! "fallback" ambiguity policy), but with explicit ownership and status codes instead of a
//! global result buffer, so it is safe to call from several threads.
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::OnceLock;

use normalizer_tr::{
    AmbiguityPolicy, MAX_INPUT_BYTES, MAX_RESULT_BYTES, NormalizeOptions, Normalizer,
};

mod okur;

pub const OK: i32 = 0;
pub const NULL_ARGUMENT: i32 = 1;
pub const INVALID_UTF8: i32 = 2;
pub const INPUT_TOO_LARGE: i32 = 3;
pub const REJECTED: i32 = 4;
pub const OUTPUT_TOO_LARGE: i32 = 5;
pub const PANIC: i32 = 6;
pub const UNAVAILABLE: i32 = 7;

static NORMALIZER: OnceLock<Option<Normalizer>> = OnceLock::new();
static YAZGI_NORMALIZER: OnceLock<Option<normalizer_tr_yazgi::Normalizer>> = OnceLock::new();

fn yazgi_normalizer() -> Option<&'static normalizer_tr_yazgi::Normalizer> {
    YAZGI_NORMALIZER.get_or_init(|| normalizer_tr_yazgi::Normalizer::new().ok()).as_ref()
}

/// Yazgı-TTS-1 front end: normalizer-tr 0.7.0 with the "preserve" policy (the model's own
/// `frontend.normalize`), so symbols are never read aloud and unresolved spans stay as written.
pub fn normalize_yazgi_str(input: &str) -> Result<String, i32> {
    use normalizer_tr_yazgi::{AmbiguityPolicy as P, MAX_INPUT_BYTES as MAX_IN, MAX_RESULT_BYTES as MAX_OUT, NormalizeOptions as O};
    if input.len() > MAX_IN {
        return Err(INPUT_TOO_LARGE);
    }
    let normalizer = yazgi_normalizer().ok_or(UNAVAILABLE)?;
    let options = O { ambiguity_policy: P::Preserve, ..Default::default() };
    let result = normalizer.normalize(input, &options).map_err(|_| REJECTED)?;
    let text = result.normalized_text().to_owned();
    if text.len() > MAX_OUT {
        return Err(OUTPUT_TOO_LARGE);
    }
    Ok(text)
}

static SEDA_NORMALIZER: OnceLock<Option<normalizer_tr_seda::Normalizer>> = OnceLock::new();
static OKUR_FRONTEND: OnceLock<okur::Frontend> = OnceLock::new();

/// Seda TTS: normalizer-tr 0.8.0 with the "fallback" policy, as its own library calls it.
pub fn normalize_seda_str(input: &str) -> Result<String, i32> {
    use normalizer_tr_seda::{AmbiguityPolicy as P, MAX_INPUT_BYTES as MAX_IN, MAX_RESULT_BYTES as MAX_OUT, NormalizeOptions as O};
    if input.len() > MAX_IN {
        return Err(INPUT_TOO_LARGE);
    }
    let normalizer = SEDA_NORMALIZER.get_or_init(|| normalizer_tr_seda::Normalizer::new().ok()).as_ref().ok_or(UNAVAILABLE)?;
    let options = O { ambiguity_policy: P::Fallback, ..Default::default() };
    let text = normalizer.normalize(input, &options).map_err(|_| REJECTED)?.normalized_text().to_owned();
    if text.len() > MAX_OUT { Err(OUTPUT_TOO_LARGE) } else { Ok(text) }
}

/// Okur TTS: the whole text front end, written Turkish in, the letters of the model out.
pub fn okur_letters_str(input: &str) -> Result<String, i32> {
    Ok(OKUR_FRONTEND.get_or_init(okur::Frontend::new).letters(input))
}

fn normalizer() -> Option<&'static Normalizer> {
    NORMALIZER.get_or_init(|| Normalizer::new().ok()).as_ref()
}

/// Safe Rust entry point shared by the C ABI and the parity tests.
pub fn normalize_str(input: &str) -> Result<String, i32> {
    if input.len() > MAX_INPUT_BYTES {
        return Err(INPUT_TOO_LARGE);
    }
    let normalizer = normalizer().ok_or(UNAVAILABLE)?;
    let options = NormalizeOptions { ambiguity_policy: AmbiguityPolicy::Fallback, ..Default::default() };
    let result = normalizer.normalize(input, &options).map_err(|_| REJECTED)?;
    let text = result.normalized_text().to_owned();
    if text.len() > MAX_RESULT_BYTES {
        return Err(OUTPUT_TOO_LARGE);
    }
    Ok(text)
}

#[unsafe(no_mangle)]
pub extern "C" fn ema_normalizer_max_input_bytes() -> usize { MAX_INPUT_BYTES }

#[unsafe(no_mangle)]
pub extern "C" fn ema_normalizer_max_output_bytes() -> usize { MAX_RESULT_BYTES }

#[unsafe(no_mangle)]
pub extern "C" fn ema_normalizer_prepare() -> i32 {
    match catch_unwind(|| normalizer().is_some()) {
        Ok(true) => OK,
        Ok(false) => UNAVAILABLE,
        Err(_) => PANIC,
    }
}

/// # Safety
/// `input` must point to `input_len` readable bytes (or be NULL with length 0); `output` and
/// `output_len` must be valid for writes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ema_normalize(
    input: *const u8,
    input_len: usize,
    output: *mut *mut u8,
    output_len: *mut usize,
) -> i32 {
    unsafe { normalize_with(normalize_str, input, input_len, output, output_len) }
}

/// Same contract as `ema_normalize`, with the Yazgı-TTS-1 normalizer (0.7.0, "preserve").
///
/// # Safety
/// See `ema_normalize`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ema_normalize_yazgi(
    input: *const u8,
    input_len: usize,
    output: *mut *mut u8,
    output_len: *mut usize,
) -> i32 {
    unsafe { normalize_with(normalize_yazgi_str, input, input_len, output, output_len) }
}

/// Same contract as `ema_normalize`, with Seda's normalizer (0.8.0, "fallback").
///
/// # Safety
/// See `ema_normalize`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ema_normalize_seda(
    input: *const u8,
    input_len: usize,
    output: *mut *mut u8,
    output_len: *mut usize,
) -> i32 {
    unsafe { normalize_with(normalize_seda_str, input, input_len, output, output_len) }
}

/// Same contract as `ema_normalize`; the output is what Okur's text network reads.
///
/// # Safety
/// See `ema_normalize`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ema_okur_letters(
    input: *const u8,
    input_len: usize,
    output: *mut *mut u8,
    output_len: *mut usize,
) -> i32 {
    unsafe { normalize_with(okur_letters_str, input, input_len, output, output_len) }
}

unsafe fn normalize_with(
    normalize: fn(&str) -> Result<String, i32>,
    input: *const u8,
    input_len: usize,
    output: *mut *mut u8,
    output_len: *mut usize,
) -> i32 {
    if output.is_null() || output_len.is_null() || (input.is_null() && input_len != 0) {
        return NULL_ARGUMENT;
    }
    unsafe {
        *output = std::ptr::null_mut();
        *output_len = 0;
    }
    if input_len > MAX_INPUT_BYTES {
        return INPUT_TOO_LARGE;
    }
    let bytes: &[u8] = if input_len == 0 { &[] } else { unsafe { std::slice::from_raw_parts(input, input_len) } };
    let Ok(text) = std::str::from_utf8(bytes) else { return INVALID_UTF8 };
    let outcome = catch_unwind(AssertUnwindSafe(|| normalize(text)));
    let normalized = match outcome {
        Ok(Ok(value)) => value,
        Ok(Err(code)) => return code,
        Err(_) => return PANIC,
    };
    if normalized.is_empty() {
        return OK;
    }
    let mut boxed = normalized.into_bytes().into_boxed_slice();
    let len = boxed.len();
    let ptr = boxed.as_mut_ptr();
    std::mem::forget(boxed);
    unsafe {
        *output = ptr;
        *output_len = len;
    }
    OK
}

/// # Safety
/// `output`/`output_len` must come from one successful `ema_normalize` call, released once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ema_normalizer_free(output: *mut u8, output_len: usize) {
    if output.is_null() {
        return;
    }
    unsafe {
        drop(Box::from_raw(std::ptr::slice_from_raw_parts_mut(output, output_len)));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn call(input: &str) -> (i32, String) {
        let mut ptr = std::ptr::null_mut();
        let mut len = 0usize;
        let status = unsafe { ema_normalize(input.as_ptr(), input.len(), &mut ptr, &mut len) };
        let text = if ptr.is_null() { String::new() } else {
            String::from_utf8(unsafe { std::slice::from_raw_parts(ptr, len) }.to_vec()).unwrap()
        };
        unsafe { ema_normalizer_free(ptr, len) };
        (status, text)
    }

    #[test]
    fn readings_match_fallback_policy() {
        assert_eq!(ema_normalizer_prepare(), OK);
        assert_eq!(call("1.250,50 TL"), (OK, "bin iki yüz elli Türk lirası elli kuruş".into()));
        assert_eq!(call("AB12; 40.03.2026; 🫠").1,
            "a be bir iki; kırk Mart iki bin yirmi altı; unikod u artı bir fe a e sıfır");
    }

    #[test]
    fn yazgi_preserve_policy_keeps_symbols_and_reads_numbers() {
        let read = |s: &str| normalize_yazgi_str(s).unwrap();
        assert_eq!(read("1.250,50 TL"), "bin iki yüz elli Türk lirası elli kuruş");
        // "preserve" leaves symbols as written instead of reading them aloud (the fallback policy would).
        assert!(read("a/b").contains('/'), "{}", read("a/b"));
        assert_eq!(normalize_yazgi_str(""), Err(REJECTED));
    }

    #[test]
    fn seda_and_okur_read_as_their_publishers_do() {
        assert_eq!(normalize_seda_str("Atatürk Mah. No: 15, 3/4, SGK").unwrap(), "Atatürk mahalle numara on beş, üç eğik çizgi dört, se ge ka");
        assert_eq!(okur_letters_str("Şirketin 3. çeyrek karı hala 25 TL").unwrap(), "şirketin üçüncü çeyrek kârı hâlâ yirmi beş türk lirası");
        assert_eq!(okur_letters_str("   ").unwrap(), "");
    }

    #[test]
    fn invalid_and_bounded_inputs() {
        let mut ptr = std::ptr::null_mut();
        let mut len = 0usize;
        let bad = [0xffu8, 0xfe];
        assert_eq!(unsafe { ema_normalize(bad.as_ptr(), 2, &mut ptr, &mut len) }, INVALID_UTF8);
        assert!(ptr.is_null());
        assert_eq!(unsafe { ema_normalize(std::ptr::null(), 0, std::ptr::null_mut(), &mut len) }, NULL_ARGUMENT);
        let big = "a ".repeat(MAX_INPUT_BYTES);
        assert_eq!(call(&big).0, INPUT_TOO_LARGE);
        assert_eq!(call("").0, REJECTED);
        assert_eq!(call("   ").0, REJECTED);
    }

    #[test]
    fn concurrent_calls_are_independent() {
        let handles: Vec<_> = (0..8).map(|i| std::thread::spawn(move || {
            for _ in 0..50 { assert_eq!(call(&format!("{i} kg")).0, OK); }
        })).collect();
        for h in handles { h.join().unwrap(); }
    }
}
