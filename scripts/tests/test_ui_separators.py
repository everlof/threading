import importlib.util
import pathlib
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / "check_ui_separators.py"
spec = importlib.util.spec_from_file_location("check_ui_separators", SCRIPT)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


class UISeparatorTests(unittest.TestCase):
    def test_counts_literals_and_ignores_comments(self):
        source = '\n'.join([
            '// "Ready · no account required" in a comment is not UI',
            'let a = "Ready · linked"',
            'let b = "plain", c = "x · y"',
            'let d = "escaped \\" · quote"',
        ])
        self.assertEqual(check.literal_count(source), 3)

    def test_a_count_may_fall_but_never_rise(self):
        baseline = {"files": {"A.swift": 2}, "catalogs": {"c": 5}}
        self.assertEqual(check.regressions({"files": {"A.swift": 1}, "catalogs": {"c": 4}}, baseline), [])
        problems = check.regressions({"files": {"A.swift": 3, "B.swift": 1}, "catalogs": {"c": 6}}, baseline)
        self.assertEqual(len(problems), 3)
        self.assertTrue(any("B.swift" in problem and "ceiling 0" in problem for problem in problems))


if __name__ == "__main__":
    unittest.main()
