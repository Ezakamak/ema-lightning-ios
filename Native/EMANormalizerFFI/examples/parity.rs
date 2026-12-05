// SPDX-License-Identifier: Apache-2.0
//! NUL-separated stdin -> NUL-separated normalized stdout, for WASM/native parity checks.
use std::io::{Read, Write};
fn main() {
    let mut input = String::new();
    std::io::stdin().read_to_string(&mut input).unwrap();
    let mut out = std::io::stdout().lock();
    for (i, item) in input.split('\0').enumerate() {
        if i > 0 { out.write_all(b"\0").unwrap(); }
        // Same observable contract as normalizer.wasm: errors return the input unchanged.
        let text = ema_normalizer_ffi::normalize_str(item).unwrap_or_else(|_| item.to_owned());
        out.write_all(text.as_bytes()).unwrap();
    }
}
