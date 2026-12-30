"""Small text buttons keep a 44 point tap target (#512). SwiftUI frames cannot be measured off a Mac, so the
label's modifiers are checked in the source."""

from pathlib import Path

UI = Path(__file__).resolve().parents[2] / "ios/NutritionCore/Sources/NutritionUI"


def label_after(file, text):
    source = (UI / file).read_text()
    assert source.count(text) == 1, f"{text!r} not found once in {file}"
    return "\n".join(source.split(text)[1].splitlines()[:6])


def test_small_text_buttons_have_44_point_targets():
    for file, text in (
        ("FirstDayChecklist.swift", 'Text("Hide checklist")'),
        ("TodayView.swift", 'Text("Add to \\(section.title)")'),
        ("WelcomeView.swift", 'Text("Restore from an export")'),
    ):
        label = label_after(file, text)
        assert "minHeight: 44" in label, file
        assert ".contentShape(Rectangle())" in label, file
