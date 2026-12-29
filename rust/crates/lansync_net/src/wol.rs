//! Wake-on-LAN Magic Packet (102 байта) и разбор MAC-адресов.

use crate::NetError;

/// Длина MAC-адреса.
pub const MAC_LEN: usize = 6;
/// Длина Magic Packet: 6 × 0xFF + 16 × MAC = 102 байта.
pub const MAGIC_PACKET_LEN: usize = 102;

/// Разобрать MAC-адрес в формате `AA:BB:CC:DD:EE:FF`, `AA-BB-...` или 12 hex.
pub fn parse_mac(mac: &str) -> Result<[u8; MAC_LEN], NetError> {
    let trimmed = mac.trim();
    let hex: String = if trimmed.contains(':') || trimmed.contains('-') {
        let separator = if trimmed.contains(':') { ':' } else { '-' };
        let parts: Vec<&str> = trimmed.split(separator).collect();
        if parts.len() != MAC_LEN || parts.iter().any(|p| p.len() != 2) {
            return Err(NetError::InvalidMac(mac.to_string()));
        }
        parts.concat()
    } else {
        if trimmed.len() != MAC_LEN * 2 {
            return Err(NetError::InvalidMac(mac.to_string()));
        }
        trimmed.to_string()
    };
    if hex.len() != MAC_LEN * 2 || !hex.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(NetError::InvalidMac(mac.to_string()));
    }
    let mut out = [0u8; MAC_LEN];
    for (i, slot) in out.iter_mut().enumerate() {
        *slot = u8::from_str_radix(&hex[2 * i..2 * i + 2], 16)
            .map_err(|_| NetError::InvalidMac(mac.to_string()))?;
    }
    Ok(out)
}

/// Проверить, что MAC пригоден как цель WoL: не нулевой, не широковещательный
/// и не мультикаст (младший бит первого октета должен быть 0).
pub fn validate_wol_target(mac: [u8; MAC_LEN]) -> Result<(), NetError> {
    if mac == [0u8; MAC_LEN] || mac == [0xFFu8; MAC_LEN] {
        return Err(NetError::InvalidWolTarget);
    }
    if mac[0] & 0x01 != 0 {
        return Err(NetError::InvalidWolTarget);
    }
    Ok(())
}

/// Собрать Magic Packet (102 байта) для MAC-адреса.
pub fn magic_packet(mac: [u8; MAC_LEN]) -> [u8; MAGIC_PACKET_LEN] {
    let mut packet = [0u8; MAGIC_PACKET_LEN];
    for b in &mut packet[..6] {
        *b = 0xFF;
    }
    for i in 0..16 {
        let start = 6 + i * MAC_LEN;
        packet[start..start + MAC_LEN].copy_from_slice(&mac);
    }
    packet
}

/// Разобрать MAC, проверить цель и собрать Magic Packet.
pub fn magic_packet_from_str(mac: &str) -> Result<[u8; MAGIC_PACKET_LEN], NetError> {
    let parsed = parse_mac(mac)?;
    validate_wol_target(parsed)?;
    Ok(magic_packet(parsed))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn magic_packet_layout() {
        let mac = [0x00, 0x11, 0x22, 0x33, 0x44, 0x55];
        let packet = magic_packet(mac);
        assert_eq!(packet.len(), 102);
        assert_eq!(&packet[..6], &[0xFF; 6]);
        for i in 0..16 {
            let start = 6 + i * 6;
            assert_eq!(&packet[start..start + 6], &mac);
        }
    }

    #[test]
    fn mac_parsing_formats() {
        let expected = [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF];
        assert_eq!(parse_mac("AA:BB:CC:DD:EE:FF").unwrap(), expected);
        assert_eq!(parse_mac("aa-bb-cc-dd-ee-ff").unwrap(), expected);
        assert_eq!(parse_mac("aabbccddeeff").unwrap(), expected);
        assert_eq!(parse_mac("  AA:BB:CC:DD:EE:FF  ").unwrap(), expected);
    }

    #[test]
    fn invalid_macs_and_targets_rejected() {
        for bad in [
            "",
            "AA:BB:CC:DD:EE",
            "AA:BB:CC:DD:EE:FF:00",
            "AA:BB:CC:DD:EE:GG",
            "AA:BB-CC:DD:EE:FF",
            "aabbccddee",
            "aabbccddeeff00",
            "AA:BB:CC:DD:EE:FFF",
        ] {
            assert!(
                matches!(parse_mac(bad), Err(NetError::InvalidMac(_))),
                "{bad:?}"
            );
        }
        // Broadcast, multicast, zero — недопустимые цели WoL.
        assert!(matches!(
            magic_packet_from_str("FF:FF:FF:FF:FF:FF"),
            Err(NetError::InvalidWolTarget)
        ));
        assert!(matches!(
            magic_packet_from_str("01:00:5E:00:00:01"),
            Err(NetError::InvalidWolTarget)
        ));
        assert!(matches!(
            magic_packet_from_str("00:00:00:00:00:00"),
            Err(NetError::InvalidWolTarget)
        ));
        assert!(magic_packet_from_str("AA:BB:CC:DD:EE:FF").is_ok());
        assert!(magic_packet_from_str("02:11:22:33:44:55").is_ok());
    }
}
