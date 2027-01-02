//! Language packs that can be downloaded.

use serde::Serialize;

pub use crate::packs::PACKS;

/// The Hugging Face commit the sizes and checksums belong to. Pinned, so an upstream update cannot
/// break downloads in released apps.
const MODELS_REVISION: &str = "92e3cd22052e233b2eec70f91f5fafb6ceda338b";
const MODELS_REPO: &str = "https://huggingface.co/TelegramMessenger/TinyASR";

/// A gzipped file on the model server and the checksum of its unpacked content.
#[derive(Debug, Clone, Copy)]
pub struct RemoteFile {
    pub remote: &'static str,
    pub gz_bytes: u64,
    pub raw_bytes: u64,
    pub sha256: &'static str,
}

impl RemoteFile {
    pub fn url(&self) -> String {
        format!(
            "{MODELS_REPO}/resolve/{MODELS_REVISION}/models/{}",
            self.remote
        )
    }
}

/// One recognition model. A pack can cover several languages.
#[derive(Debug, Clone, Copy)]
pub struct ModelPack {
    pub key: &'static str,
    /// Codes as the model file names them, some of them dialects or spelling variants.
    pub languages: &'static [&'static str],
    pub model: RemoteFile,
}

impl ModelPack {
    /// Whether this pack can recognize `code` (exact match ignoring case/`-`/`_`, or matching its
    /// base language such as `"en"` against `["en-US", "en-CA", "en-GB", "en-AU"]`).
    pub fn serves(&self, code: &str) -> bool {
        let target = base_lang(code);
        self.languages.iter().any(|l| base_lang(l) == target)
    }
}

/// Files used with every pack: voice activity detection, language detection and paragraphs.
pub static VAD: RemoteFile = RemoteFile {
    remote: "silero_vad.onnx.gz",
    gz_bytes: 1_936_861,
    raw_bytes: 2_204_103,
    sha256: "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31",
};
pub static LANGUAGE_ID: RemoteFile = RemoteFile {
    remote: "tinylid.bin.gz",
    gz_bytes: 3_877_996,
    raw_bytes: 4_443_098,
    sha256: "fd4535843d26625a3267b5ca269e145007c62188da718672930bb409653e64bc",
};
pub static PARAGRAPHS: RemoteFile = RemoteFile {
    remote: "tinypar.tpar.gz",
    gz_bytes: 714_826,
    raw_bytes: 809_036,
    sha256: "0a1d94dd4580a67ba3a38946ff66681e2640bf02e411604410a12b6103896ac9",
};

/// A language the user can pick.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Language {
    /// Code to pass back for recognition.
    pub code: &'static str,
    /// BCP 47 tag, for the platform's own localized language names.
    pub tag: &'static str,
    /// Pack to download when no installed one has the language.
    pub pack: &'static str,
}

pub fn find_pack(key: &str) -> Option<&'static ModelPack> {
    PACKS.iter().find(|pack| pack.key == key)
}

/// Base language code before `-` or `_`, lowercased for matching (upstream `INTEGRATION.md`).
fn base_lang(code: &str) -> String {
    code.split(['-', '_'])
        .next()
        .unwrap_or(code)
        .to_ascii_lowercase()
}

/// Model format version of a pack per upstream `models.json` (`en` is TZF8 / version 11).
fn pack_version(pack: &ModelPack) -> u32 {
    if pack.key == "en" { 11 } else { 10 }
}

/// Packs that can serve `code`, ordered by upstream's `INTEGRATION.md` rule:
/// highest version (<= `tinyasr::version()`), then most variants of that base language,
/// then the pack that specializes in `code` (lists it earliest).
/// Keeping older multi-language packs (e.g. `en-ru-uk`, `en-es-it-pt`) after `en` lets
/// existing offline users keep dictating in English until the new `en` pack is downloaded.
pub fn packs_for(code: &str) -> Vec<&'static ModelPack> {
    let lib_version = tinyasr::version();
    let target_base = base_lang(code);
    let mut found: Vec<_> = PACKS
        .iter()
        .filter(|pack| pack_version(pack) <= lib_version)
        .filter_map(|pack| {
            let variants = pack
                .languages
                .iter()
                .filter(|l| base_lang(l) == target_base)
                .count();
            if variants == 0 {
                return None;
            }
            let exact = pack.languages.iter().position(|l| {
                l.len() == code.len()
                    && l.bytes().zip(code.bytes()).all(|(a, b)| {
                        a.eq_ignore_ascii_case(&b)
                            || (matches!(a, b'-' | b'_') && matches!(b, b'-' | b'_'))
                    })
            });
            let pos = exact.or_else(|| {
                pack.languages
                    .iter()
                    .position(|l| base_lang(l) == target_base)
            })?;
            // Exact match beats base-only match when version and variant count tie.
            Some((
                std::cmp::Reverse(pack_version(pack)),
                std::cmp::Reverse(variants),
                exact.is_none(),
                pos,
                pack,
            ))
        })
        .collect();
    found.sort_by_key(|(ver, vars, not_exact, pos, _)| (*ver, *vars, *not_exact, *pos));
    found.into_iter().map(|(_, _, _, _, pack)| pack).collect()
}

/// Language codes exposed for a pack in `catalogue_json`. For regional-only packs whose
/// offered language is the bare base code (such as `en` covering `en-US`, `en-CA`, `en-GB`,
/// `en-AU`), include the bare base code so existing apps recognize the pack as serving `"en"`
/// instead of discarding it as unused.
fn pack_json_languages(pack: &ModelPack) -> Vec<&'static str> {
    let mut langs: Vec<&'static str> = pack
        .languages
        .iter()
        .copied()
        .filter(|code| tag_of(code).is_some())
        .collect();
    if pack.key == "en" && !langs.contains(&"en") {
        langs.push("en");
    }
    langs
}

/// The BCP 47 tag of a model's language code, or `None` for variants not offered to the user:
/// regional dialects of Arabic and alternative scripts of a language that is already listed.
fn tag_of(code: &'static str) -> Option<&'static str> {
    Some(match code {
        "sr_latn" => "sr-Latn",
        "no-Bokmål" => "nb",
        "no-Nynorsk" => "nn",
        "ku-Kurmanji" => "kmr",
        "ku-Sorani" => "ckb",
        "uz-Latn" | "uz-Cyrl" | "zh-Hans" | "zh-Hant" => code,
        _ if code.contains(['-', '_']) => return None,
        _ => code,
    })
}

/// Every language on offer, sorted by code.
pub fn languages() -> Vec<Language> {
    let mut all: Vec<Language> = PACKS
        .iter()
        .flat_map(|pack| pack.languages)
        .filter_map(|&code| {
            Some(Language {
                code,
                tag: tag_of(code)?,
                pack: packs_for(code).first()?.key,
            })
        })
        .collect();
    all.sort_by_key(|language| language.code);
    all.dedup();
    all
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct PackInfo {
    key: &'static str,
    languages: Vec<&'static str>,
    download_bytes: u64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct CatalogueInfo {
    languages: Vec<Language>,
    packs: Vec<PackInfo>,
    shared_download_bytes: u64,
}

/// The catalogue as JSON for the apps; see `loquara_catalogue_json` in the C header.
pub fn to_json() -> String {
    let info = CatalogueInfo {
        languages: languages(),
        packs: PACKS
            .iter()
            .map(|pack| PackInfo {
                key: pack.key,
                languages: pack_json_languages(pack),
                download_bytes: pack.model.gz_bytes,
            })
            .collect(),
        shared_download_bytes: VAD.gz_bytes + LANGUAGE_ID.gz_bytes + PARAGRAPHS.gz_bytes,
    };
    // Plain data, which cannot fail.
    serde_json::to_string(&info).unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;

    #[test]
    fn packs_are_unique_and_have_valid_checksums() {
        let keys: HashSet<_> = PACKS.iter().map(|p| p.key).collect();
        assert_eq!(keys.len(), PACKS.len());
        let files = PACKS.iter().map(|p| &p.model);
        for file in files.chain([&VAD, &LANGUAGE_ID, &PARAGRAPHS]) {
            assert_eq!(file.sha256.len(), 64, "{}", file.remote);
            assert!(file.sha256.bytes().all(|b| b.is_ascii_hexdigit()));
            assert!(file.gz_bytes < file.raw_bytes);
        }
    }

    #[test]
    fn a_language_prefers_the_pack_specialised_in_it() {
        let en_packs: Vec<_> = packs_for("en").into_iter().map(|p| p.key).collect();
        assert_eq!(en_packs[0], "en");
        assert!(en_packs.contains(&"en-ru-uk"));
        assert!(en_packs.contains(&"en-es-it-pt"));
        assert!(find_pack("en").unwrap().serves("en"));
        assert!(find_pack("en").unwrap().serves("en-GB"));
        assert!(find_pack("en-ru-uk").unwrap().serves("en"));
        assert!(find_pack("en-ru-uk").unwrap().serves("ru"));
        assert!(!find_pack("en").unwrap().serves("ru"));
        assert_eq!(packs_for("en-GB")[0].key, "en");
        assert_eq!(packs_for("en_us")[0].key, "en");
        assert_eq!(packs_for("ru")[0].key, "en-ru-uk");
        assert_eq!(packs_for("fa")[0].key, "fa");
        assert_eq!(packs_for("bn")[0].key, "bn");
        assert_eq!(packs_for("uk")[0].key, "en-ru-uk");
        assert!(packs_for("xx").is_empty());
    }

    #[test]
    fn offers_each_language_once_with_a_platform_tag() {
        let all = languages();
        let codes: HashSet<_> = all.iter().map(|l| l.code).collect();
        assert_eq!(codes.len(), all.len());
        let tag = |code| all.iter().find(|l| l.code == code).map(|l| l.tag);
        assert_eq!(tag("pl"), Some("pl"));
        assert_eq!(tag("sr_latn"), Some("sr-Latn"));
        assert_eq!(tag("no-Bokmål"), Some("nb"));
        assert_eq!(tag("zh-Hant"), Some("zh-Hant"));
        assert_eq!(tag("ar-Levantine"), None);
        assert_eq!(tag("ja-Kana"), None);
        assert!(all.iter().all(|l| l.tag.is_ascii()));
    }

    #[test]
    fn json_lists_languages_and_packs() {
        let json: serde_json::Value = serde_json::from_str(&to_json()).unwrap();
        assert_eq!(json["packs"].as_array().unwrap().len(), PACKS.len());
        assert!(json["sharedDownloadBytes"].as_u64().unwrap() > 6_000_000);
        let polish = json["languages"]
            .as_array()
            .unwrap()
            .iter()
            .find(|l| l["code"] == "pl")
            .unwrap();
        assert_eq!(polish["pack"], "pl-cs-sk");
        let english = json["languages"]
            .as_array()
            .unwrap()
            .iter()
            .find(|l| l["code"] == "en")
            .unwrap();
        assert_eq!(english["pack"], "en");
        let en_pack = json["packs"]
            .as_array()
            .unwrap()
            .iter()
            .find(|p| p["key"] == "en")
            .unwrap();
        assert!(
            en_pack["languages"]
                .as_array()
                .unwrap()
                .iter()
                .any(|c| c == "en")
        );
    }
}
