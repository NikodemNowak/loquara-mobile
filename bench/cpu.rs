// The features of this processor the engine asks for, one per line.
fn main() {
    macro_rules! print { ($($f:tt)*) => { $(if std::is_x86_feature_detected!($f) { println!("{}", $f); })* } }
    print!("sse4.1" "avx" "avx2" "fma" "f16c" "avxvnni" "avx512f" "avx512bw" "avx512dq" "avx512vl" "avx512vnni");
}
