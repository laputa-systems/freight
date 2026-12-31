#[test]
fn reads_the_table_of_another_package() {
    assert_eq!(include_str!("../../alone/table.txt"), "1 2 3\n");
}
