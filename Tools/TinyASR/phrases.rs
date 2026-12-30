// Editroom addition to src/ffi.rs. Use the explicit phrase API so two-character
// Chinese terms are not removed by the chat title / description heuristics.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn editroom_phrases(f: *mut CFile, list: *const c_char, score: f32) {
    // SAFETY: Same ownership and NUL-terminated UTF-8 contract as tinyasr_file_set_context.
    let Some(f) = (unsafe { f.as_mut() }) else { return };
    let phrases: Vec<&str> = unsafe { text(list) }.lines().take(64).collect();
    f.f.set_context_phrases(&phrases, score);
}
