use musicmeta_core::core::confidence;

#[test]
fn test_confidence() {
    assert_eq!(confidence::classify(0.95, 0.40, Some(1.0)), confidence::HIGH);
    assert_eq!(confidence::classify(0.95, 0.90, Some(1.0)), confidence::MEDIUM);
    assert_eq!(confidence::classify(0.5, 0.0, Some(1.0)), confidence::LOW);
    assert_eq!(confidence::classify(0.2, 0.0, Some(1.0)), confidence::NONE);
}
