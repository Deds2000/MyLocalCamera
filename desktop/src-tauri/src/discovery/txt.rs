//! TXT do anúncio mDNS (`docs/protocol.md` §5): somente `v`, `id`, `name`, `port`.
//!
//! **Nenhum segredo** (token, `deviceKey`, ticket) entra no TXT — cobre por UT-5.06.
//! A lista branca de chaves é `v,id,name,port`; chaves desconhecidas são ignoradas na
//! leitura (parse) e nunca emitidas (build).

/// Campos TXT válidos (lista branca `v,id,name,port`).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TxtFields {
    pub version: u32,
    pub id: String,
    pub name: String,
    pub port: u16,
}

/// Limite do campo `name`, mesmo limite da URI de pareamento.
pub const NAME_MAX_CHARS: usize = 64;

/// Monta o TXT como pares chave/valor na ordem da lista branca. `name` é truncado a
/// [`NAME_MAX_CHARS`] caracteres (fronteira de karakter, sem cortar UTF-8 ao meio).
pub fn build_txt(pc_id: &str, name: &str, port: u16) -> Vec<(String, String)> {
    vec![
        ("v".to_owned(), "1".to_owned()),
        ("id".to_owned(), pc_id.to_owned()),
        ("name".to_owned(), truncate_chars(name, NAME_MAX_CHARS)),
        ("port".to_owned(), port.to_string()),
    ]
}

/// Interpreta pares TXT; `None` quando `v` != 1, `id` ausente/vazio ou `port` inválido.
/// Chaves fora da lista branca são ignoradas.
pub fn parse_txt(pairs: &[(String, String)]) -> Option<TxtFields> {
    let mut version: Option<String> = None;
    let mut id: Option<String> = None;
    let mut name: Option<String> = None;
    let mut port: Option<String> = None;
    for (key, value) in pairs {
        match key.as_str() {
            "v" => version = Some(value.clone()),
            "id" => id = Some(value.clone()),
            "name" => name = Some(value.clone()),
            "port" => port = Some(value.clone()),
            _ => {}
        }
    }
    if version.as_deref() != Some("1") {
        return None;
    }
    let id = id?;
    if id.is_empty() {
        return None;
    }
    let port = port?.parse().ok()?;
    Some(TxtFields {
        version: 1,
        id,
        name: name.unwrap_or_default(),
        port,
    })
}

/// Trunca a `max` primeiros caracteres (coleta por `char`, portanto nunca divide UTF-8).
pub fn truncate_chars(value: &str, max: usize) -> String {
    value.chars().take(max).collect()
}

#[cfg(test)]
mod tests {
    use super::{NAME_MAX_CHARS, build_txt, parse_txt, truncate_chars};

    fn keys(pairs: &[(String, String)]) -> Vec<&str> {
        pairs.iter().map(|(k, _)| k.as_str()).collect()
    }

    #[test]
    fn txt_somente_lista_branca_v_id_name_port() {
        let pairs = build_txt("pc-123", "Meu PC", 48_650);
        assert_eq!(keys(&pairs), vec!["v", "id", "name", "port"]);
        assert!(pairs.contains(&("v".to_owned(), "1".to_owned())));
        assert!(pairs.contains(&("id".to_owned(), "pc-123".to_owned())));
        assert!(pairs.contains(&("name".to_owned(), "Meu PC".to_owned())));
        assert!(pairs.contains(&("port".to_owned(), "48650".to_owned())));
    }

    #[test]
    fn txt_nenhum_valor_contem_segredo_de_teste() {
        // UT-5.06: gerar um "segredo" realista e provar que nenhum byte do TXT o contém.
        let token = "0123456789abcdef0123456789abcdef";
        let device_key = "-----BEGIN PRIVATE KEY-----SECRET-----";
        let pairs = build_txt("pc-123", "Meu PC", 48_650);
        let blob: String = pairs
            .iter()
            .flat_map(|(k, v)| [k.clone(), v.clone()])
            .collect::<Vec<_>>()
            .join("|");
        assert!(!blob.contains(token));
        assert!(!blob.contains(device_key));
        assert!(!blob.contains("token"));
        assert!(!blob.contains("deviceKey"));
    }

    #[test]
    fn nome_truncado_a_64_caracteres_sem_dividir_utf8() {
        let longo = "é".repeat(100); // multibyte
        let truncado = truncate_chars(&longo, NAME_MAX_CHARS);
        assert_eq!(truncado.chars().count(), NAME_MAX_CHARS);
        let pares = build_txt("pc", &longo, 1);
        let nome = pares.iter().find(|(k, _)| k == "name").unwrap().1.clone();
        assert_eq!(nome.chars().count(), NAME_MAX_CHARS);
    }

    #[test]
    fn parse_idempotente_build_parse_roundtrip() {
        let pairs = build_txt("pc-abc", "PC & câmera", 49_001);
        let campos = parse_txt(&pairs).expect("parse");
        assert_eq!(campos.version, 1);
        assert_eq!(campos.id, "pc-abc");
        assert_eq!(campos.name, "PC & câmera");
        assert_eq!(campos.port, 49_001);
    }

    #[test]
    fn parse_ignora_chave_fora_da_lista_branca() {
        let mut pairs = build_txt("pc", "PC", 1);
        pairs.push(("token".to_owned(), "segredo".to_owned()));
        let campos = parse_txt(&pairs).expect("parse ignora extra");
        assert_eq!(campos.id, "pc");
    }

    #[test]
    fn parse_rejeita_versao_errada_id_vazio_ou_porta_invalida() {
        assert!(parse_txt(&[("v".into(), "2".into()), ("id".into(), "x".into())]).is_none());
        assert!(parse_txt(&[("v".into(), "1".into()), ("id".into(), "".into())]).is_none());
        assert!(
            parse_txt(&[
                ("v".into(), "1".into()),
                ("id".into(), "x".into()),
                ("port".into(), "abc".into())
            ])
            .is_none()
        );
        assert!(parse_txt(&[("id".into(), "x".into())]).is_none()); // sem v
    }
}
