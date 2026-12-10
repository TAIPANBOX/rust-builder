/* The C half of the smoke test: proves the target's C compiler ran and its
 * object was linked into the Rust binary. */
int smoke_answer(int a, int b) { return a * 10 + b; }
