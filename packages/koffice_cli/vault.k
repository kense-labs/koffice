namespace office_cli;

fn cmd_crypto(cmd: const u8[:], file: const u8[:], argv: const u8[:][:], out_path: const u8[:], as_json: bool) -> i64 {
    if cmd == "encrypt" {
        let pw = flag_val(argv, "--password");
        if pw.len == 0 || out_path.len == 0 {
            return emit_err(as_json, "use.office.usage", "encrypt requires --password and --output");
        }
        var iters = kcrypto::VAULT_DEFAULT_ITERS;
        let is_f = flag_val(argv, "--iterations");
        if is_f.len > 0 { let iv, oki = parse_int(is_f); if oki { iters = iv; } }
        var raw: u8[>..] = [];
        if !os::read_file(file, raw) {
            return emit_err(as_json, "office.io.read_failed", str("Cannot read file: ", file));
        }
        var salt: u8[16] = [0; 16];
        var nonce: u8[12] = [0; 12];
        let _ = kcrypto::derive_salt_nonce(str(file, "|", out_path)[..], raw[..], salt[..], nonce[..]);
        var sealed: u8[>..] = [];
        if !kcrypto::vault_seal(raw[..], pw, salt[..], nonce[..], iters, sealed) {
            return emit_err(as_json, "office.crypto.encrypt_failed", "AES-256-GCM vault encryption failed");
        }
        if !os::write_file(out_path, sealed[..]) {
            return emit_err(as_json, "office.io.write_failed", str("Cannot write vault: ", out_path));
        }
        emit_ok(as_json, str("Encrypted ", raw.len, " bytes -> ", sealed.len, " bytes (", out_path, ")"),
            str("{\"action\":\"encrypt\",\"algorithm\":\"aes-256-gcm\",\"iterations\":", iters, ",\"plaintextBytes\":", raw.len, ",\"vaultBytes\":", sealed.len, "}"));
        return 0;
    }
    if cmd == "decrypt" {
        let pw = flag_val(argv, "--password");
        if pw.len == 0 || out_path.len == 0 {
            return emit_err(as_json, "use.office.usage", "decrypt requires --password and --output");
        }
        var blob: u8[>..] = [];
        if !os::read_file(file, blob) {
            return emit_err(as_json, "office.io.read_failed", str("Cannot read vault: ", file));
        }
        var plain: u8[>..] = [];
        if !kcrypto::vault_open(blob[..], pw, plain) {
            return emit_err(as_json, "office.crypto.auth_failed", "AES-256-GCM authentication failed (wrong password or tampered vault)");
        }
        if !os::write_file(out_path, plain[..]) {
            return emit_err(as_json, "office.io.write_failed", str("Cannot write plaintext: ", out_path));
        }
        emit_ok(as_json, str("Decrypted ", plain.len, " bytes -> ", out_path),
            str("{\"action\":\"decrypt\",\"algorithm\":\"aes-256-gcm\",\"plaintextBytes\":", plain.len, "}"));
        return 0;
    }
    if cmd == "sign" {
        var seed: u8[>..] = [];
        let from_pipe = has_flag(argv, "--key-stdin");
        if from_pipe {
            if has_flag(argv, "--key-hex") || !read_line(seed) { return emit_err(as_json, "use.office.usage", "supply exactly one signing seed"); }
        } else { seed.append(flag_val(argv, "--key-hex")); }
        let key_hex = trim(seed[..]);
        if key_hex.len != 64 { return emit_err(as_json, "use.office.usage", "sign requires a 64-hex seed via --key-stdin or --key-hex"); }
        var raw: u8[>..] = [];
        if !os::read_file(file, raw) {
            return emit_err(as_json, "office.io.read_failed", str("Cannot read file: ", file));
        }
        var receipt: u8[>..] = [];
        if !kcrypto::sign_audit_receipt_json(key_hex, file, raw[..], receipt) {
            return emit_err(as_json, "office.crypto.sign_failed", "Ed25519 signing failed (expect 64-hex-char 32-byte seed)");
        }
        if out_path.len > 0 && !os::write_file(out_path, receipt[..]) { return emit_err(as_json, "office.io.write_failed", "Cannot write signature"); }
        emit_ok(as_json, receipt[..], receipt[..]);
        return 0;
    }
    if cmd == "verify-sig" {
        let pub_hex = flag_val(argv, "--pub-hex");
        let sig_hex = flag_val(argv, "--sig-hex");
        if pub_hex.len == 0 || sig_hex.len == 0 {
            return emit_err(as_json, "use.office.usage", "verify-sig requires --pub-hex and --sig-hex");
        }
        var raw: u8[>..] = [];
        if !os::read_file(file, raw) {
            return emit_err(as_json, "office.io.read_failed", str("Cannot read file: ", file));
        }
        let okv = kcrypto::ed25519_verify_hex(pub_hex, raw[..], sig_hex);
        if !okv {
            return emit_err(as_json, "office.crypto.sig_invalid", "Ed25519 signature verification failed");
        }
        emit_ok(as_json, "Ed25519 signature verified.", "{\"action\":\"verify-sig\",\"algorithm\":\"ed25519\",\"valid\":true}");
        return 0;
    }
    return emit_err(as_json,"use.cli.invalid_usage","Unknown cryptography command");
}
