//! Self-Updater: Ed25519-подпись манифеста/ассета, SHA-256, атомарный план
//! замены/откат, контракт `SelfReplacer` (`self_replace`-совместимый).

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use ed25519_dalek::{Signature, Signer, SigningKey, VerifyingKey};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::ProError;

/// Префикс подписываемого payload манифеста.
pub const MANIFEST_PAYLOAD_PREFIX: &str = "lansync-update-manifest-v2";

/// Тип ассета обновления.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AssetKind {
    WindowsExe,
    WindowsService,
    AndroidApk,
    Other,
}

impl AssetKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::WindowsExe => "windows_exe",
            Self::WindowsService => "windows_service",
            Self::AndroidApk => "android_apk",
            Self::Other => "other",
        }
    }
}

/// Ассет обновления.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UpdateAsset {
    pub name: String,
    pub url: String,
    pub sha256: String,
    pub size_bytes: u64,
    pub kind: AssetKind,
    /// Необязательная Ed25519-подпись 32-байтового SHA-256 digest ассета
    /// (hex, 128 символов). Если задана — обязательна к проверке.
    pub signature_hex: Option<String>,
}

/// Подписанный манифест обновления.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UpdateManifest {
    pub version: String,
    pub channel: String,
    pub published_at_sec: i64,
    pub assets: Vec<UpdateAsset>,
    pub signature_hex: String,
}

fn hex_encode(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        out.push_str(&format!("{b:02x}"));
    }
    out
}

fn decode_hex(input: &str) -> Result<Vec<u8>, ProError> {
    let bytes = input.as_bytes();
    if bytes.len() % 2 != 0 {
        return Err(ProError::InvalidParam("нечётная длина hex".into()));
    }
    let mut out = Vec::with_capacity(bytes.len() / 2);
    for pair in bytes.as_chunks::<2>().0 {
        let hi = (pair[0] as char)
            .to_digit(16)
            .ok_or_else(|| ProError::InvalidParam("некорректный hex".into()))?;
        let lo = (pair[1] as char)
            .to_digit(16)
            .ok_or_else(|| ProError::InvalidParam("некорректный hex".into()))?;
        out.push(((hi << 4) | lo) as u8);
    }
    Ok(out)
}

fn is_hex_str(s: &str, len: usize) -> bool {
    s.len() == len && s.bytes().all(|b| b.is_ascii_hexdigit())
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (x, y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

/// SHA-256 в нижнем hex.
pub fn sha256_hex(bytes: &[u8]) -> String {
    let digest = Sha256::digest(bytes);
    hex_encode(&digest)
}

fn sha256_digest(bytes: &[u8]) -> [u8; 32] {
    let digest = Sha256::digest(bytes);
    let mut out = [0u8; 32];
    out.copy_from_slice(&digest);
    out
}

fn validate_version(version: &str) -> bool {
    if version.is_empty() || version.len() > 32 {
        return false;
    }
    let core = version.split(['-', '+']).next().unwrap_or_default();
    let parts: Vec<&str> = core.split('.').collect();
    if parts.len() != 3
        || parts
            .iter()
            .any(|p| p.is_empty() || !p.bytes().all(|b| b.is_ascii_digit()))
    {
        return false;
    }
    version
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '+'))
}

fn validate_file_name(name: &str) -> bool {
    if name.is_empty() || name.len() > 128 || name == "." || name == ".." {
        return false;
    }
    if name.contains("..") {
        return false;
    }
    !name.chars().any(|c| {
        c.is_control() || matches!(c, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|')
    })
}

fn validate_url(url: &str) -> bool {
    url.starts_with("https://")
        && url.len() > 8
        && url.len() <= 2048
        && !url.chars().any(|c| c.is_whitespace() || c.is_control())
}

fn validate_manifest_content(manifest: &UpdateManifest) -> Result<(), ProError> {
    if !validate_version(&manifest.version) {
        return Err(ProError::InvalidParam(format!(
            "некорректная версия манифеста: {:?}",
            manifest.version
        )));
    }
    if manifest.channel.trim().is_empty() || manifest.channel.len() > 32 {
        return Err(ProError::InvalidParam("некорректный канал".into()));
    }
    if manifest.assets.is_empty() {
        return Err(ProError::InvalidParam(
            "манифест не содержит ассетов".into(),
        ));
    }
    let mut seen = Vec::new();
    for asset in &manifest.assets {
        if !validate_file_name(&asset.name) {
            return Err(ProError::InvalidParam(format!(
                "небезопасное имя ассета: {:?}",
                asset.name
            )));
        }
        if seen.contains(&asset.name) {
            return Err(ProError::InvalidParam(format!(
                "дублирующийся ассет: {}",
                asset.name
            )));
        }
        seen.push(asset.name.clone());
        if !validate_url(&asset.url) {
            return Err(ProError::InvalidParam(format!(
                "URL ассета {} должен быть https без пробелов",
                asset.name
            )));
        }
        if !is_hex_str(&asset.sha256, 64) {
            return Err(ProError::InvalidParam(format!(
                "sha256 ассета {} должен быть 64 hex-символа",
                asset.name
            )));
        }
        if asset.size_bytes == 0 {
            return Err(ProError::InvalidParam(format!(
                "размер ассета {} должен быть > 0",
                asset.name
            )));
        }
        if let Some(sig) = &asset.signature_hex {
            if !is_hex_str(sig, 128) {
                return Err(ProError::InvalidParam(format!(
                    "подпись ассета {} должна быть 128 hex-символов",
                    asset.name
                )));
            }
        }
    }
    Ok(())
}

fn manifest_signing_payload(manifest: &UpdateManifest) -> Vec<u8> {
    let mut payload = format!(
        "{MANIFEST_PAYLOAD_PREFIX}\nversion={}\nchannel={}\npublished_at_sec={}\n",
        manifest.version, manifest.channel, manifest.published_at_sec
    );
    for asset in &manifest.assets {
        payload.push_str(&format!(
            "asset={}|kind={}|url={}|sha256={}|size={}|signature={}\n",
            asset.name,
            asset.kind.as_str(),
            asset.url,
            asset.sha256.to_ascii_lowercase(),
            asset.size_bytes,
            asset
                .signature_hex
                .as_deref()
                .unwrap_or("")
                .to_ascii_lowercase()
        ));
    }
    payload.into_bytes()
}

/// Подписать манифест Ed25519-ключом (заполняет `signature_hex`).
pub fn sign_manifest(
    manifest: &mut UpdateManifest,
    signing_key: &SigningKey,
) -> Result<(), ProError> {
    validate_manifest_content(manifest)?;
    let payload = manifest_signing_payload(manifest);
    let signature = signing_key.sign(&payload);
    manifest.signature_hex = hex_encode(&signature.to_bytes());
    Ok(())
}

/// Проверить структуру манифеста и Ed25519-подпись.
pub fn verify_manifest(
    manifest: &UpdateManifest,
    verifying_key: &VerifyingKey,
) -> Result<(), ProError> {
    validate_manifest_content(manifest)?;
    let sig_bytes = decode_hex(&manifest.signature_hex)
        .map_err(|_| ProError::InvalidSignature("некорректный hex подписи манифеста".into()))?;
    if sig_bytes.len() != 64 {
        return Err(ProError::InvalidSignature(
            "подпись манифеста должна быть 64 байта".into(),
        ));
    }
    let sig_arr: [u8; 64] = sig_bytes
        .try_into()
        .map_err(|_| ProError::InvalidSignature("размер подписи".into()))?;
    let signature = Signature::from_bytes(&sig_arr);
    let payload = manifest_signing_payload(manifest);
    verifying_key
        .verify_strict(&payload, &signature)
        .map_err(|_| ProError::InvalidSignature("подпись манифеста недействительна".into()))
}

/// Разобрать JSON манифеста и проверить подпись.
pub fn parse_and_verify_manifest(
    json: &str,
    verifying_key: &VerifyingKey,
) -> Result<UpdateManifest, ProError> {
    let manifest: UpdateManifest =
        serde_json::from_str(json).map_err(|e| ProError::Serialization(e.to_string()))?;
    verify_manifest(&manifest, verifying_key)?;
    Ok(manifest)
}

/// Подписать ассет: Ed25519-подпись 32-байтового SHA-256 digest из
/// `asset.sha256`.
pub fn sign_asset(asset: &mut UpdateAsset, signing_key: &SigningKey) -> Result<(), ProError> {
    if !is_hex_str(&asset.sha256, 64) {
        return Err(ProError::AssetVerification(
            "sha256 ассета должен быть 64 hex-символа".into(),
        ));
    }
    let digest =
        decode_hex(&asset.sha256).map_err(|e| ProError::AssetVerification(format!("{e}")))?;
    let signature = signing_key.sign(&digest);
    asset.signature_hex = Some(hex_encode(&signature.to_bytes()));
    Ok(())
}

/// Проверить ассет: размер, SHA-256 и (если задана) Ed25519-подпись digest.
pub fn verify_asset(
    asset: &UpdateAsset,
    bytes: &[u8],
    verifying_key: Option<&VerifyingKey>,
) -> Result<(), ProError> {
    if !is_hex_str(&asset.sha256, 64) {
        return Err(ProError::AssetVerification(
            "некорректный sha256 в манифесте".into(),
        ));
    }
    if bytes.len() as u64 != asset.size_bytes {
        return Err(ProError::AssetVerification(format!(
            "размер {} не совпадает с манифестом {}",
            bytes.len(),
            asset.size_bytes
        )));
    }
    let digest = sha256_digest(bytes);
    let expected = decode_hex(&asset.sha256)
        .map_err(|_| ProError::AssetVerification("некорректный sha256".into()))?;
    if !constant_time_eq(&digest, &expected) {
        return Err(ProError::AssetVerification(
            "SHA-256 ассета не совпадает".into(),
        ));
    }
    if let Some(sig_hex) = &asset.signature_hex {
        let key = verifying_key.ok_or_else(|| {
            ProError::InvalidSignature("нет публичного ключа для подписи ассета".into())
        })?;
        let sig_bytes = decode_hex(sig_hex)
            .map_err(|_| ProError::InvalidSignature("некорректный hex подписи ассета".into()))?;
        if sig_bytes.len() != 64 {
            return Err(ProError::InvalidSignature(
                "подпись ассета должна быть 64 байта".into(),
            ));
        }
        let sig_arr: [u8; 64] = sig_bytes
            .try_into()
            .map_err(|_| ProError::InvalidSignature("размер подписи ассета".into()))?;
        let signature = Signature::from_bytes(&sig_arr);
        key.verify_strict(&digest, &signature)
            .map_err(|_| ProError::InvalidSignature("подпись ассета недействительна".into()))?;
    }
    Ok(())
}

/// Цель обновления.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UpdateTarget {
    WindowsExe { current_path: PathBuf },
    WindowsService { current_path: PathBuf },
    AndroidApk,
}

impl UpdateTarget {
    fn current_path(&self) -> Option<&Path> {
        match self {
            Self::WindowsExe { current_path } | Self::WindowsService { current_path } => {
                Some(current_path.as_path())
            }
            Self::AndroidApk => None,
        }
    }
}

/// Шаг плана замены/отката.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ReplaceStep {
    VerifyStaged { path: PathBuf },
    BackupCurrent { from: PathBuf, backup: PathBuf },
    AtomicReplace { staged: PathBuf, target: PathBuf },
    InstallAndroidApk { staged: PathBuf },
    WriteCompletionMarker { path: PathBuf },
    RestoreBackup { from_backup: PathBuf, to: PathBuf },
    RemoveStaged { path: PathBuf },
}

/// План атомарной замены.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReplacementPlan {
    pub target: UpdateTarget,
    pub version: String,
    pub staged_path: PathBuf,
    pub backup_path: Option<PathBuf>,
    pub completion_marker: PathBuf,
    pub steps: Vec<ReplaceStep>,
}

fn backup_path_for(current: &Path) -> PathBuf {
    let mut os = current.as_os_str().to_os_string();
    os.push(".bak");
    PathBuf::from(os)
}

fn marker_dir(base: &Path) -> PathBuf {
    match base.parent() {
        Some(parent) if !parent.as_os_str().is_empty() => parent.to_path_buf(),
        _ => PathBuf::from("."),
    }
}

/// Построить план замены.
///
/// Windows: VerifyStaged → BackupCurrent → AtomicReplace → маркер.
/// Android: VerifyStaged → InstallAndroidApk → маркер (установка APK — ОС).
pub fn plan_replacement(
    target: &UpdateTarget,
    staged_path: &Path,
    version: &str,
) -> Result<ReplacementPlan, ProError> {
    if staged_path.as_os_str().is_empty() {
        return Err(ProError::InvalidParam("пустой путь staged-файла".into()));
    }
    if !validate_version(version) {
        return Err(ProError::InvalidParam(format!(
            "некорректная версия: {version:?}"
        )));
    }
    match target {
        UpdateTarget::WindowsExe { current_path }
        | UpdateTarget::WindowsService { current_path } => {
            if current_path.as_os_str().is_empty() {
                return Err(ProError::InvalidParam(
                    "пустой путь текущего бинарника".into(),
                ));
            }
            if current_path == staged_path {
                return Err(ProError::InvalidParam(
                    "staged-файл не может совпадать с целевым".into(),
                ));
            }
            let backup = backup_path_for(current_path);
            let marker = marker_dir(current_path).join(format!(".lansync-update-{version}.done"));
            let steps = vec![
                ReplaceStep::VerifyStaged {
                    path: staged_path.to_path_buf(),
                },
                ReplaceStep::BackupCurrent {
                    from: current_path.clone(),
                    backup: backup.clone(),
                },
                ReplaceStep::AtomicReplace {
                    staged: staged_path.to_path_buf(),
                    target: current_path.clone(),
                },
                ReplaceStep::WriteCompletionMarker {
                    path: marker.clone(),
                },
            ];
            Ok(ReplacementPlan {
                target: target.clone(),
                version: version.to_string(),
                staged_path: staged_path.to_path_buf(),
                backup_path: Some(backup),
                completion_marker: marker,
                steps,
            })
        }
        UpdateTarget::AndroidApk => {
            let marker = marker_dir(staged_path).join(format!(".lansync-update-{version}.done"));
            let steps = vec![
                ReplaceStep::VerifyStaged {
                    path: staged_path.to_path_buf(),
                },
                ReplaceStep::InstallAndroidApk {
                    staged: staged_path.to_path_buf(),
                },
                ReplaceStep::WriteCompletionMarker {
                    path: marker.clone(),
                },
            ];
            Ok(ReplacementPlan {
                target: UpdateTarget::AndroidApk,
                version: version.to_string(),
                staged_path: staged_path.to_path_buf(),
                backup_path: None,
                completion_marker: marker,
                steps,
            })
        }
    }
}

/// План отката (только Windows-бинарники/службы; APK откатывается установкой
/// предыдущей версии через ОС).
pub fn plan_rollback(plan: &ReplacementPlan) -> Result<Vec<ReplaceStep>, ProError> {
    match (&plan.target, &plan.backup_path) {
        (UpdateTarget::AndroidApk, _) => Err(ProError::RollbackUnsupported(
            "Android APK: откат выполняется установкой предыдущей версии".into(),
        )),
        (_, None) => Err(ProError::RollbackUnsupported(
            "в плане отсутствует резервная копия".into(),
        )),
        (target, Some(backup)) => {
            let current = target
                .current_path()
                .ok_or_else(|| ProError::RollbackUnsupported("неизвестная цель отката".into()))?;
            Ok(vec![ReplaceStep::RestoreBackup {
                from_backup: backup.clone(),
                to: current.to_path_buf(),
            }])
        }
    }
}

/// Контракт self-replace адаптера (реализация на Windows — `self_replace` /
/// `MoveFileEx`, в тестах — `SimulatedSelfReplacer`).
pub trait SelfReplacer {
    fn replace(&mut self, plan: &ReplacementPlan) -> Result<(), ProError>;
    fn rollback(&mut self, plan: &ReplacementPlan) -> Result<(), ProError>;
}

/// Простая in-memory ФС для проверки планов замены.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SimulatedFs {
    files: BTreeMap<PathBuf, Vec<u8>>,
}

impl SimulatedFs {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn insert(&mut self, path: impl Into<PathBuf>, bytes: impl Into<Vec<u8>>) {
        self.files.insert(path.into(), bytes.into());
    }

    pub fn get(&self, path: &Path) -> Option<&[u8]> {
        self.files.get(path).map(|v| v.as_slice())
    }

    pub fn exists(&self, path: &Path) -> bool {
        self.files.contains_key(path)
    }

    pub fn remove(&mut self, path: &Path) -> Option<Vec<u8>> {
        self.files.remove(path)
    }

    pub fn files(&self) -> &BTreeMap<PathBuf, Vec<u8>> {
        &self.files
    }
}

/// Симулятор self-replace с инъекцией сбоя для проверки отката.
#[derive(Debug, Clone, Default)]
pub struct SimulatedSelfReplacer {
    pub fs: SimulatedFs,
    /// Индекс шага в `plan.steps`, на котором симулируется сбой.
    pub fail_at_step: Option<usize>,
    /// Успешно выполненные шаги (для аудита).
    pub executed_steps: Vec<ReplaceStep>,
}

impl SimulatedSelfReplacer {
    pub fn new(fs: SimulatedFs) -> Self {
        Self {
            fs,
            fail_at_step: None,
            executed_steps: Vec::new(),
        }
    }

    pub fn with_failure(fs: SimulatedFs, step_index: usize) -> Self {
        Self {
            fs,
            fail_at_step: Some(step_index),
            executed_steps: Vec::new(),
        }
    }

    fn execute_step(&mut self, step: &ReplaceStep) -> Result<(), ProError> {
        match step {
            ReplaceStep::VerifyStaged { path } => {
                if !self.fs.exists(path) {
                    return Err(ProError::AssetVerification(format!(
                        "staged-файл отсутствует: {}",
                        path.display()
                    )));
                }
            }
            ReplaceStep::BackupCurrent { from, backup } => {
                let bytes = self.fs.get(from).map(|b| b.to_vec()).ok_or_else(|| {
                    ProError::AssetVerification(format!(
                        "текущий файл отсутствует: {}",
                        from.display()
                    ))
                })?;
                self.fs.insert(backup.clone(), bytes);
            }
            ReplaceStep::AtomicReplace { staged, target } => {
                let bytes = self.fs.get(staged).map(|b| b.to_vec()).ok_or_else(|| {
                    ProError::AssetVerification(format!(
                        "staged-файл отсутствует: {}",
                        staged.display()
                    ))
                })?;
                self.fs.remove(staged);
                self.fs.insert(target.clone(), bytes);
            }
            ReplaceStep::InstallAndroidApk { staged } => {
                if !self.fs.exists(staged) {
                    return Err(ProError::AssetVerification(format!(
                        "APK отсутствует: {}",
                        staged.display()
                    )));
                }
            }
            ReplaceStep::WriteCompletionMarker { path } => {
                self.fs.insert(path.clone(), b"ok".to_vec());
            }
            ReplaceStep::RestoreBackup { from_backup, to } => {
                let bytes = self
                    .fs
                    .get(from_backup)
                    .map(|b| b.to_vec())
                    .ok_or_else(|| {
                        ProError::RollbackUnsupported(format!(
                            "резервная копия отсутствует: {}",
                            from_backup.display()
                        ))
                    })?;
                self.fs.remove(from_backup);
                self.fs.insert(to.clone(), bytes);
            }
            ReplaceStep::RemoveStaged { path } => {
                self.fs.remove(path);
            }
        }
        self.executed_steps.push(step.clone());
        Ok(())
    }
}

impl SelfReplacer for SimulatedSelfReplacer {
    fn replace(&mut self, plan: &ReplacementPlan) -> Result<(), ProError> {
        for (idx, step) in plan.steps.iter().enumerate() {
            if self.fail_at_step == Some(idx) {
                return Err(ProError::AssetVerification(format!(
                    "симулированный сбой на шаге {idx}: {step:?}"
                )));
            }
            self.execute_step(step)?;
        }
        Ok(())
    }

    fn rollback(&mut self, plan: &ReplacementPlan) -> Result<(), ProError> {
        let steps = plan_rollback(plan)?;
        for step in &steps {
            self.execute_step(step)?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SEED: [u8; 32] = [7u8; 32];

    fn keypair() -> (SigningKey, VerifyingKey) {
        let signing = SigningKey::from_bytes(&SEED);
        let verifying = signing.verifying_key();
        (signing, verifying)
    }

    fn asset_for(bytes: &[u8], name: &str, kind: AssetKind) -> UpdateAsset {
        UpdateAsset {
            name: name.to_string(),
            url: format!("https://github.com/thodstein/lan-sync/releases/download/v2.1.0/{name}"),
            sha256: sha256_hex(bytes),
            size_bytes: bytes.len() as u64,
            kind,
            signature_hex: None,
        }
    }

    fn signed_manifest(asset_bytes: &[u8]) -> (UpdateManifest, SigningKey, VerifyingKey) {
        let (signing, verifying) = keypair();
        let mut asset = asset_for(asset_bytes, "lan_sync.exe", AssetKind::WindowsExe);
        sign_asset(&mut asset, &signing).unwrap();
        let mut manifest = UpdateManifest {
            version: "2.1.0".into(),
            channel: "stable".into(),
            published_at_sec: 1_800_000_000,
            assets: vec![asset],
            signature_hex: String::new(),
        };
        sign_manifest(&mut manifest, &signing).unwrap();
        (manifest, signing, verifying)
    }

    #[test]
    fn manifest_sign_verify_json_roundtrip() {
        let new_exe = b"new exe bytes v2.1.0".to_vec();
        let (manifest, signing, verifying) = signed_manifest(&new_exe);
        assert!(is_hex_str(&manifest.signature_hex, 128));
        assert!(is_hex_str(
            manifest.assets[0].signature_hex.as_deref().unwrap(),
            128
        ));
        verify_manifest(&manifest, &verifying).unwrap();

        // JSON-сериализация и проверка.
        let json = serde_json::to_string(&manifest).unwrap();
        let parsed = parse_and_verify_manifest(&json, &verifying).unwrap();
        assert_eq!(parsed, manifest);

        // Подмена любого поля ломает подпись.
        let mut tampered = manifest.clone();
        tampered.version = "9.9.9".into();
        assert!(matches!(
            verify_manifest(&tampered, &verifying),
            Err(ProError::InvalidSignature(_))
        ));
        let mut tampered = manifest.clone();
        tampered.assets[0].sha256 = "0".repeat(64);
        assert!(verify_manifest(&tampered, &verifying).is_err());
        let mut tampered = manifest.clone();
        tampered
            .assets
            .push(asset_for(b"extra", "extra.bin", AssetKind::Other));
        assert!(verify_manifest(&tampered, &verifying).is_err());
        // Чужой ключ.
        let other = SigningKey::from_bytes(&[8u8; 32]).verifying_key();
        assert!(verify_manifest(&manifest, &other).is_err());
        // Порча подписи.
        let mut bad_sig = manifest.clone();
        bad_sig.signature_hex = format!("00{}", &manifest.signature_hex[2..]);
        assert!(verify_manifest(&bad_sig, &verifying).is_err());
        // Пустая подпись.
        let mut empty = manifest.clone();
        empty.signature_hex.clear();
        assert!(verify_manifest(&empty, &verifying).is_err());
        // Подпись другим ключом.
        let mut wrong_signer = manifest.clone();
        sign_manifest(&mut wrong_signer, &SigningKey::from_bytes(&[9u8; 32])).unwrap();
        assert!(verify_manifest(&wrong_signer, &verifying).is_err());
        // Валидная подпись после переподписи правильным ключом.
        let mut resigned = manifest.clone();
        resigned.published_at_sec += 1;
        sign_manifest(&mut resigned, &signing).unwrap();
        verify_manifest(&resigned, &verifying).unwrap();
    }

    #[test]
    fn manifest_validation_rejects_bad_fields() {
        let exe = b"payload";
        let (manifest, signing, verifying) = signed_manifest(exe);
        // URL только https.
        let mut m = manifest.clone();
        m.assets[0].url = "http://example.com/a.exe".into();
        sign_manifest(&mut m, &signing).unwrap_err();
        assert!(verify_manifest(&m, &verifying).is_err());
        // Небезопасные имена ассетов.
        for bad_name in [
            "../evil.exe",
            "a/b.exe",
            "a\\b.exe",
            "C:evil",
            "",
            "..",
            "a..b",
        ] {
            let mut m = manifest.clone();
            m.assets[0].name = bad_name.into();
            assert!(validate_manifest_content(&m).is_err(), "{bad_name:?}");
        }
        // Кривой sha256 / размер 0 / плохая версия / пустые ассеты.
        let mut m = manifest.clone();
        m.assets[0].sha256 = "xyz".into();
        assert!(validate_manifest_content(&m).is_err());
        let mut m = manifest.clone();
        m.assets[0].size_bytes = 0;
        assert!(validate_manifest_content(&m).is_err());
        let mut m = manifest.clone();
        m.version = "2.1".into();
        assert!(validate_manifest_content(&m).is_err());
        let mut m = manifest.clone();
        m.assets.clear();
        assert!(validate_manifest_content(&m).is_err());
        // Дубликат имени ассета.
        let mut m = manifest.clone();
        let dup = m.assets[0].clone();
        m.assets.push(dup);
        assert!(validate_manifest_content(&m).is_err());
        // Некорректная подпись ассета в манифесте.
        let mut m = manifest.clone();
        m.assets[0].signature_hex = Some("zz".into());
        assert!(validate_manifest_content(&m).is_err());
        // Пре-релизные версии допустимы.
        assert!(validate_version("2.1.0-beta.1"));
        assert!(!validate_version("v2.1.0"));
        assert!(!validate_version("2.1.0;rm"));
        // Битый JSON.
        assert!(parse_and_verify_manifest("{not json", &verifying).is_err());
    }

    #[test]
    fn asset_verification_hash_size_and_signature() {
        let payload = b"binary payload for v2.1.0".to_vec();
        let (mut asset, signing, verifying) = {
            let (signing, verifying) = keypair();
            let mut asset = asset_for(&payload, "lan_sync.exe", AssetKind::WindowsExe);
            sign_asset(&mut asset, &signing).unwrap();
            (asset, signing, verifying)
        };
        verify_asset(&asset, &payload, Some(&verifying)).unwrap();
        // Без ключа нельзя проверить подписанный ассет.
        assert!(matches!(
            verify_asset(&asset, &payload, None),
            Err(ProError::InvalidSignature(_))
        ));
        // Подмена байта → SHA-256 не совпадает.
        let mut tampered = payload.clone();
        tampered[0] ^= 0x01;
        assert!(matches!(
            verify_asset(&asset, &tampered, Some(&verifying)),
            Err(ProError::AssetVerification(_))
        ));
        // Неверный размер.
        let mut short = payload.clone();
        short.pop();
        assert!(matches!(
            verify_asset(&asset, &short, Some(&verifying)),
            Err(ProError::AssetVerification(_))
        ));
        // Неверный ключ / подмена подписи ассета.
        let other_key = SigningKey::from_bytes(&[9u8; 32]).verifying_key();
        assert!(matches!(
            verify_asset(&asset, &payload, Some(&other_key)),
            Err(ProError::InvalidSignature(_))
        ));
        let mut bad_sig = asset.clone();
        let mut sig = bad_sig.signature_hex.unwrap();
        sig.replace_range(..2, if sig.starts_with("00") { "ff" } else { "00" });
        bad_sig.signature_hex = Some(sig);
        assert!(matches!(
            verify_asset(&bad_sig, &payload, Some(&verifying)),
            Err(ProError::InvalidSignature(_))
        ));
        // Ассет без подписи проверяется по SHA-256/размеру.
        asset.signature_hex = None;
        verify_asset(&asset, &payload, None).unwrap();
        // known sha256 vector: "abc".
        assert_eq!(
            sha256_hex(b"abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
        // Подпись ассета с невалидным sha256 в манифесте.
        let mut bad_asset = asset_for(&payload, "x.bin", AssetKind::Other);
        bad_asset.sha256 = "not-hex".into();
        assert!(sign_asset(&mut bad_asset, &signing).is_err());
    }

    #[test]
    fn full_windows_update_flow_with_atomic_replace_and_backup() {
        let old_exe = b"old exe v2.0.0".to_vec();
        let new_exe = b"new exe v2.1.0".to_vec();
        let (manifest, _signing, verifying) = signed_manifest(&new_exe);
        verify_manifest(&manifest, &verifying).unwrap();
        verify_asset(&manifest.assets[0], &new_exe, Some(&verifying)).unwrap();

        let current = PathBuf::from("/app/lan_sync.exe");
        let staged = PathBuf::from("/app/.sync-tmp/lan_sync_v2.1.0.exe");
        let target = UpdateTarget::WindowsExe {
            current_path: current.clone(),
        };
        let plan = plan_replacement(&target, &staged, &manifest.version).unwrap();
        assert_eq!(
            plan.backup_path,
            Some(PathBuf::from("/app/lan_sync.exe.bak"))
        );
        assert_eq!(plan.steps.len(), 4);
        assert_eq!(
            plan.steps[0],
            ReplaceStep::VerifyStaged {
                path: staged.clone()
            }
        );
        assert_eq!(
            plan.steps[2],
            ReplaceStep::AtomicReplace {
                staged: staged.clone(),
                target: current.clone()
            }
        );
        assert_eq!(
            plan.completion_marker,
            PathBuf::from("/app/.lansync-update-2.1.0.done")
        );

        let mut fs = SimulatedFs::new();
        fs.insert(current.clone(), old_exe.clone());
        fs.insert(staged.clone(), new_exe.clone());
        let mut replacer = SimulatedSelfReplacer::new(fs);
        replacer.replace(&plan).unwrap();
        assert_eq!(replacer.fs.get(&current).unwrap(), new_exe.as_slice());
        assert!(!replacer.fs.exists(&staged));
        assert_eq!(
            replacer
                .fs
                .get(&PathBuf::from("/app/lan_sync.exe.bak"))
                .unwrap(),
            old_exe.as_slice()
        );
        assert_eq!(replacer.fs.get(&plan.completion_marker).unwrap(), b"ok");
        assert_eq!(replacer.executed_steps.len(), 4);

        // Откат восстанавливает старый бинарник из backup.
        replacer.rollback(&plan).unwrap();
        assert_eq!(replacer.fs.get(&current).unwrap(), old_exe.as_slice());
        assert!(!replacer.fs.exists(&PathBuf::from("/app/lan_sync.exe.bak")));
    }

    #[test]
    fn failure_mid_replace_then_rollback_restores_old_binary() {
        let old_exe = b"old".to_vec();
        let new_exe = b"new".to_vec();
        let current = PathBuf::from("/app/lan_sync.exe");
        let staged = PathBuf::from("/app/staged/lan_sync.exe");
        let plan = plan_replacement(
            &UpdateTarget::WindowsExe {
                current_path: current.clone(),
            },
            &staged,
            "2.1.0",
        )
        .unwrap();
        let mut fs = SimulatedFs::new();
        fs.insert(current.clone(), old_exe.clone());
        fs.insert(staged.clone(), new_exe.clone());
        // Сбой на шаге AtomicReplace (индекс 2): backup уже создан, цель не тронута.
        let mut replacer = SimulatedSelfReplacer::with_failure(fs, 2);
        let err = replacer.replace(&plan).unwrap_err();
        assert!(matches!(err, ProError::AssetVerification(_)));
        assert_eq!(replacer.fs.get(&current).unwrap(), old_exe.as_slice());
        assert!(replacer.fs.exists(&PathBuf::from("/app/lan_sync.exe.bak")));
        // Откат возвращает исходное состояние.
        replacer.rollback(&plan).unwrap();
        assert_eq!(replacer.fs.get(&current).unwrap(), old_exe.as_slice());
        assert!(!replacer.fs.exists(&PathBuf::from("/app/lan_sync.exe.bak")));

        // Отсутствующий staged-файл обнаруживается на первом шаге.
        let mut empty_fs = SimulatedFs::new();
        empty_fs.insert(current.clone(), old_exe.clone());
        let mut replacer = SimulatedSelfReplacer::new(empty_fs);
        assert!(replacer.replace(&plan).is_err());
        assert!(replacer.rollback(&plan).is_err()); // backup ещё не создан
    }

    #[test]
    fn android_plan_and_plan_validation() {
        let staged = PathBuf::from("/sdcard/Download/lan-sync-2.1.0.apk");
        let plan = plan_replacement(&UpdateTarget::AndroidApk, &staged, "2.1.0").unwrap();
        assert!(plan.backup_path.is_none());
        assert_eq!(plan.steps.len(), 3);
        assert_eq!(
            plan.steps[1],
            ReplaceStep::InstallAndroidApk {
                staged: staged.clone()
            }
        );
        // Откат APK не поддерживается планом.
        assert!(matches!(
            plan_rollback(&plan),
            Err(ProError::RollbackUnsupported(_))
        ));
        let mut fs = SimulatedFs::new();
        fs.insert(staged.clone(), b"apk bytes".to_vec());
        let mut replacer = SimulatedSelfReplacer::new(fs);
        replacer.replace(&plan).unwrap();
        assert!(replacer.fs.exists(&plan.completion_marker));
        assert!(replacer.rollback(&plan).is_err());

        // WindowsService тоже поддерживает атомарную замену.
        let svc = PathBuf::from("/svc/lansync_power.exe");
        let svc_plan = plan_replacement(
            &UpdateTarget::WindowsService {
                current_path: svc.clone(),
            },
            &PathBuf::from("/svc/staged.exe"),
            "2.1.0-beta.1",
        )
        .unwrap();
        assert_eq!(
            svc_plan.backup_path,
            Some(PathBuf::from("/svc/lansync_power.exe.bak"))
        );
        // Ошибки валидации плана.
        assert!(plan_replacement(&UpdateTarget::AndroidApk, &PathBuf::new(), "2.1.0").is_err());
        assert!(plan_replacement(&UpdateTarget::AndroidApk, &staged, "bad version").is_err());
        assert!(plan_replacement(
            &UpdateTarget::WindowsExe {
                current_path: PathBuf::from("/app/x.exe")
            },
            &PathBuf::from("/app/x.exe"),
            "2.1.0"
        )
        .is_err());
        assert!(plan_replacement(
            &UpdateTarget::WindowsExe {
                current_path: PathBuf::new()
            },
            &staged,
            "2.1.0"
        )
        .is_err());
    }
}
