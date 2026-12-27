
// --- Added by Sator (Scripts/build-idevice.sh): Wi-Fi tunnel that never starts pairing ---

/// Opens an RPPairing tunnel using an existing pairing only. Unlike tunnel_create_rppairing,
/// a failed pair-verify returns an error instead of falling back to pairing setup, which
/// would show a prompt on the device. The device must also prove it is the paired one, so a
/// pairing record without the device's key (`rp_pairing_file_has_peer_key`) is refused before
/// connecting. The whole attempt (TCP connect, verify, tunnel and
/// RSD handshake) must finish within `timeout_secs`.
///
/// # Safety
/// Pointers must be valid; `pairing_file` must be a handle from this library.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tunnel_create_rppairing_verified(
    addr: *const idevice_sockaddr,
    addr_len: idevice_socklen_t,
    hostname: *const c_char,
    pairing_file: *mut RpPairingFileHandle,
    timeout_secs: u64,
    out_adapter: *mut *mut AdapterHandle,
    out_handshake: *mut *mut RsdHandshakeHandle,
) -> *mut IdeviceFfiError {
    if addr.is_null()
        || hostname.is_null()
        || pairing_file.is_null()
        || out_adapter.is_null()
        || out_handshake.is_null()
    {
        return ffi_err!(IdeviceError::FfiInvalidArg);
    }

    let socket_addr = match crate::util::c_socket_to_rust(addr as *const SockAddr, addr_len) {
        Ok(a) => a,
        Err(e) => return ffi_err!(e),
    };
    let host = match unsafe { CStr::from_ptr(hostname) }.to_str() {
        Ok(s) => s.to_string(),
        Err(_) => return ffi_err!(IdeviceError::FfiInvalidString),
    };
    let rpf = unsafe { &mut (*pairing_file).0 };
    if rpf.peer.is_none() {
        return ffi_err!(idevice::remote_pairing::errors::RemotePairingError::PeerNotVerified);
    }

    let res = run_sync_local(async {
        let attempt = async {
            let stream = tokio::net::TcpStream::connect(socket_addr)
                .await
                .map_err(|e| IdeviceError::InternalError(format!("connect: {e}")))?;
            let mut rpc = RemotePairingClient::new(RpPairingSocket::new(stream), &host);
            rpc.attempt_pair_verify().await?;
            rpc.validate_pairing(rpf).await?;
            finish_tunnel(&mut rpc, socket_addr).await
        };
        tokio::time::timeout(std::time::Duration::from_secs(timeout_secs), attempt)
            .await
            .map_err(|_| IdeviceError::Timeout)?
    });

    match res {
        Ok((adapter, handshake)) => {
            write_result(adapter, handshake, out_adapter, out_handshake);
            null_mut()
        }
        Err(e) => ffi_err!(e),
    }
}
