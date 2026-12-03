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

pub const OK: i32 = 0;
pub const NULL_ARGUMENT: i32 = 1;
pub const INVALID_UTF8: i32 = 2;
pub const INPUT_TOO_LARGE: i32 = 3;
pub const REJECTED: i32 = 4;
pub const OUTPUT_TOO_LARGE: i32 = 5;
pub const PANIC: i32 = 6;
pub const UNAVAILABLE: i32 = 7;

static NORMALIZER: OnceLock<Option<Normalizer>> = OnceLock::new();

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
    let outcome = catch_unwind(AssertUnwindSafe(|| normalize_str(text)));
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
