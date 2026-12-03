//! The ordinary R-free job checks the complete shipped dependency lock.
#[test]
fn spill_does_not_restore_the_unmaintained_temporal_dependency() {
    let lock = include_str!("../../Cargo.lock");
    for name in ["arrow-array", "chrono"] {
        assert!(
            !lock
                .lines()
                .any(|line| line == format!("name = \"{name}\"")),
            "the shipped lock reintroduced {name}"
        );
    }
}
