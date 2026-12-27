
// --- Added by Sator (Scripts/build-idevice.sh): plist buffers with matching frees ---

/// Serializes a plist to binary. Free `out_data` with `idevice_data_free(out_data, out_len)`.
///
/// plist_to_bin's buffer can't be freed correctly: its plist_mem_free sizes the
/// allocation by the first NUL byte, and binary plists contain NULs.
///
/// # Safety
/// `plist` must be a valid plist from this library; `out_data` and `out_len` must be non-null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sator_plist_to_bin(
    plist: plist_ffi::plist_t,
    out_data: *mut *mut u8,
    out_len: *mut usize,
) -> *mut IdeviceFfiError {
    if plist.is_null() || out_data.is_null() || out_len.is_null() {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let value = unsafe { &mut *plist }.borrow_self();
    let mut bytes = Vec::new();
    if let Err(e) = plist::to_writer_binary(&mut bytes, &*value) {
        return ffi_err!(IdeviceError::Plist(e));
    }
    let bytes = bytes.into_boxed_slice();
    unsafe {
        *out_len = bytes.len();
        *out_data = Box::into_raw(bytes) as *mut u8;
    }
    std::ptr::null_mut()
}

/// Frees the array installation_proxy_browse returns: each plist and the array itself.
/// idevice_plist_array_free frees only the plists, and can't free the array in general
/// because some callers allocate theirs differently.
///
/// # Safety
/// `plists` must come from installation_proxy_browse with this `len`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sator_plist_array_free(plists: *mut plist_ffi::plist_t, len: usize) {
    if plists.is_null() {
        return;
    }
    let array = unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(plists, len)) };
    for &plist in array.iter() {
        if !plist.is_null() {
            unsafe { plist_ffi::creation::plist_free(plist) };
        }
    }
}
