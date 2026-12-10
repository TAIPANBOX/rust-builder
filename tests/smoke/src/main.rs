unsafe extern "C" {
    fn smoke_answer(a: i32, b: i32) -> i32;
}

fn main() {
    // SAFETY: smoke_answer is a pure C function over two ints.
    let got = unsafe { smoke_answer(4, 2) };
    assert_eq!(got, 42, "the C object linked but returned the wrong value");
    println!("smoke: C says {got}");
}
