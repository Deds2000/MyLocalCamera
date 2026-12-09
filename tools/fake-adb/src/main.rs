//! Executável falso do `adb` para testes (F5-T12). Veja `lib.rs` para o formato do roteiro.
fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    std::process::exit(fake_adb::run(&args));
}
