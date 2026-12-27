
// --- Added by Sator (Scripts/build-idevice.sh): Home Screen layout read/write ---
//
// The layout crosses the FFI as binary plist bytes, serialized from plist::Value here,
// so dates and integers reach the caller exactly as SpringBoard sent them.

fn sator_optional_cstr(ptr: *const std::ffi::c_char) -> Result<Option<String>, IdeviceError> {
    if ptr.is_null() {
        return Ok(None);
    }
    match unsafe { CStr::from_ptr(ptr) }.to_str() {
        Ok(s) => Ok(Some(s.to_string())),
        Err(_) => Err(IdeviceError::FfiInvalidString),
    }
}

/// Gets the Home Screen layout (icon state) as a binary plist.
///
/// `format_version` may be NULL. Free `out_data` with `idevice_data_free(out_data, out_len)`.
///
/// # Safety
/// `client` must be a valid handle from this library; `out_data` and `out_len` must be non-null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn springboard_services_get_icon_state(
    client: *mut SpringBoardServicesClientHandle,
    format_version: *const std::ffi::c_char,
    out_data: *mut *mut u8,
    out_len: *mut usize,
) -> *mut IdeviceFfiError {
    if client.is_null() || out_data.is_null() || out_len.is_null() {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let version = match sator_optional_cstr(format_version) {
        Ok(v) => v,
        Err(e) => return ffi_err!(e),
    };

    let res: Result<plist::Value, IdeviceError> = run_sync_local(async move {
        let client_ref = unsafe { &mut (*client).0 };
        client_ref.get_icon_state(version.as_deref()).await
    });

    let value = match res {
        Ok(value) => value,
        Err(e) => return ffi_err!(e),
    };
    let mut bytes = Vec::new();
    if let Err(e) = plist::to_writer_binary(&mut bytes, &value) {
        return ffi_err!(IdeviceError::Plist(e));
    }
    let bytes = bytes.into_boxed_slice();
    unsafe {
        *out_len = bytes.len();
        *out_data = Box::into_raw(bytes) as *mut u8;
    }
    null_mut()
}

/// Writes a Home Screen layout (icon state) given as plist bytes (binary or XML).
///
/// `format_version` may be NULL.
///
/// # Safety
/// `client` must be a valid handle from this library; `data` must point to `len` readable bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn springboard_services_set_icon_state(
    client: *mut SpringBoardServicesClientHandle,
    data: *const u8,
    len: usize,
    format_version: *const std::ffi::c_char,
) -> *mut IdeviceFfiError {
    if client.is_null() || data.is_null() {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }
    let version = match sator_optional_cstr(format_version) {
        Ok(v) => v,
        Err(e) => return ffi_err!(e),
    };
    let value: plist::Value = match plist::from_bytes(unsafe { std::slice::from_raw_parts(data, len) }) {
        Ok(v) => v,
        Err(e) => return ffi_err!(IdeviceError::Plist(e)),
    };

    let res: Result<(), IdeviceError> = run_sync_local(async move {
        let client_ref = unsafe { &mut (*client).0 };
        client_ref
            .set_icon_state_with_version(value, version.as_deref())
            .await
    });

    match res {
        Ok(()) => null_mut(),
        Err(e) => ffi_err!(e),
    }
}
