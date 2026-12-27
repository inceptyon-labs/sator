
// --- Added by Sator (Scripts/build-idevice.sh): match Bonjour services to a pairing ---

/// Returns true if a `_remotepairing._tcp` service's TXT `authTag` was published by the
/// device this pairing record belongs to. Lets a host find its paired device among the
/// services on the network without connecting to any of them (connecting with the wrong
/// record starts pairing setup, which shows a prompt on that device).
///
/// # Safety
/// `handle` must be a valid handle from this library; the strings must be valid C strings.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rp_pairing_file_matches_auth_tag(
    handle: *const RpPairingFileHandle,
    service_identifier: *const std::ffi::c_char,
    auth_tag: *const std::ffi::c_char,
) -> bool {
    if handle.is_null() || service_identifier.is_null() || auth_tag.is_null() {
        return false;
    }
    let Some(alt_irk) = (unsafe { &(*handle).0 }).alt_irk() else {
        return false;
    };
    let identifier = unsafe { std::ffi::CStr::from_ptr(service_identifier) }.to_str();
    let tag = unsafe { std::ffi::CStr::from_ptr(auth_tag) }.to_str();
    match (identifier, tag) {
        (Ok(identifier), Ok(tag)) => PeerDevice::validate_auth_tag(alt_irk, identifier, tag),
        _ => false,
    }
}

/// Whether this pairing record holds the device's key, which pair-verify needs to check that
/// the device answering is the paired one. Records made before the key was kept don't.
///
/// # Safety
/// `handle` must be a valid handle from this library.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rp_pairing_file_has_peer_key(handle: *const RpPairingFileHandle) -> bool {
    !handle.is_null() && unsafe { &(*handle).0 }.peer.is_some()
}
