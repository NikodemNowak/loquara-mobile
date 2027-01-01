//! Language packs that can be downloaded.

use serde::Serialize;

pub use crate::packs::PACKS;

/// The Hugging Face commit the sizes and checksums belong to. Pinned, so an upstream update cannot
/// break downloads in released apps.
const MODELS_REVISION: &str = "0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239";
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

/// Packs with the language, the one specialised in it first: a model lists its main language first.
pub fn packs_for(code: &str) -> Vec<&'static ModelPack> {
    let mut found: Vec<_> = PACKS
        .iter()
        .filter_map(|pack| Some((pack.languages.iter().position(|l| *l == code)?, pack)))
        .collect();
    found.sort_by_key(|(position, _)| *position);
    found.into_iter().map(|(_, pack)| pack).collect()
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
                languages: pack
                    .languages
                    .iter()
                    .copied()
                    .filter(|code| tag_of(code).is_some())
                    .collect(),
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
        assert_eq!(packs_for("en")[0].key, "en-es-it-pt");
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
    }
}
