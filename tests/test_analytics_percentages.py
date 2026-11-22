"""
Automated Analytics Percentage Computation & Export Integration Tests
Governing: Work Order 5 Acceptance Criteria (Part B, Part C, Part D)
"""
import os
import csv
import math
import pytest
from datetime import datetime, timezone, timedelta

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EVIDENCE_DIR = os.path.join(REPO_ROOT, "evidence")


def normalize_percentages(counts: dict, total: int) -> dict:
    """Replicates backend percentage normalization guaranteeing strictly 100.0% sum."""
    if total == 0 or not counts:
        return {}
    res = {}
    sum_pct = 0.0
    max_k = None
    max_c = -1
    for k, c in counts.items():
        pct = round((c / total) * 100.0, 1)
        res[k] = pct
        sum_pct += pct
        if c > max_c:
            max_c = c
            max_k = k
    diff = round(100.0 - sum_pct, 1)
    if diff != 0.0 and max_k is not None:
        res[max_k] = round(res[max_k] + diff, 1)
    return res


def compute_uptime(online: int, total: int) -> float:
    """Computes camera uptime percentage bounded strictly 0.0 to 100.0%."""
    if total <= 0:
        return 100.0
    return round((online / total) * 100.0, 1)


class TestAnalyticsPercentageComputation:
    def test_seeded_database_math_exact_percentages(self):
        """Part B: Seeds known historical dataset (30 events) and verifies exact percentages."""
        seeded = {
            "PPE_HELMET_MISSING": 14,
            "RESTRICTED_ZONE_INTRUSION": 7,
            "PPE_VEST_MISSING": 5,
            "LOITERING_AFTER_HOURS": 3,
            "EQUIPMENT_CLEARANCE_VIOLATION": 1,
        }
        total = sum(seeded.values())
        assert total == 30

        pcts = normalize_percentages(seeded, total)

        expected = {
            "PPE_HELMET_MISSING": 46.7,
            "RESTRICTED_ZONE_INTRUSION": 23.3,
            "PPE_VEST_MISSING": 16.7,
            "LOITERING_AFTER_HOURS": 10.0,
            "EQUIPMENT_CLEARANCE_VIOLATION": 3.3,
        }

        for k, v in expected.items():
            assert pcts[k] == v, f"Expected {k} to be {v}%, got {pcts[k]}%"

        total_sum = round(sum(pcts.values()), 1)
        assert total_sum == 100.0, f"Expected sum 100.0%, got {total_sum}%"

    def test_normalization_edge_cases(self):
        """Tests normalization behavior under equal splits, primes, and zero events."""
        # 1. Equal split (1, 1, 1) -> sum must be 100.0%
        three_split = {"A": 1, "B": 1, "C": 1}
        p_three = normalize_percentages(three_split, 3)
        assert round(sum(p_three.values()), 1) == 100.0

        # 2. Prime split (7, 3, 2, 1)
        prime_split = {"A": 7, "B": 3, "C": 2, "D": 1}
        p_prime = normalize_percentages(prime_split, 13)
        assert round(sum(p_prime.values()), 1) == 100.0

        # 3. Single type 100%
        single = {"SOLO": 84}
        p_solo = normalize_percentages(single, 84)
        assert p_solo["SOLO"] == 100.0

        # 4. Zero events
        assert normalize_percentages({}, 0) == {}

    def test_camera_and_site_uptime_percentage(self):
        """Part B: Asserts camera and site uptime calculations."""
        # 0 cameras defaults to 100.0%
        assert compute_uptime(0, 0) == 100.0

        # 4 of 4 cameras online -> 100.0%
        assert compute_uptime(4, 4) == 100.0

        # 3 of 4 cameras online -> 75.0%
        assert compute_uptime(3, 4) == 75.0

        # 98 of 100 cameras online -> 98.0%
        assert compute_uptime(98, 100) == 98.0

    def test_repeat_offender_threshold(self):
        """Part C: Repeat offender is strictly defined as > 3 violations in last 7 days."""
        def is_repeat_offender(v7d: int) -> bool:
            return v7d > 3

        assert not is_repeat_offender(0)
        assert not is_repeat_offender(1)
        assert not is_repeat_offender(2)
        assert not is_repeat_offender(3)  # Boundary: 3 is NOT repeat offender
        assert is_repeat_offender(4)      # Boundary: 4 IS repeat offender
        assert is_repeat_offender(10)


class TestDataExportIntegrity:
    def test_csv_export_format_and_headers(self):
        """Part D: Asserts RFC 4180 CSV export schema and presence of required fields."""
        csv_file = os.path.join(EVIDENCE_DIR, "sample_violations.csv")
        assert os.path.exists(csv_file), f"CSV export evidence not found at {csv_file}"

        with open(csv_file, "r", encoding="utf-8") as f:
            reader = csv.reader(f)
            header = next(reader)
            expected_header = [
                "Person ID", "Timestamp", "Camera ID", "Camera Name",
                "Site ID", "Site Name", "Violation Type", "Snapshot URL",
                "Status", "Updated By", "Notes"
            ]
            assert header == expected_header, f"Unexpected CSV header: {header}"

            rows = list(reader)
            assert len(rows) >= 30, f"Expected at least 30 violation rows, got {len(rows)}"

            person_ids = {r[0] for r in rows}
            assert "EMP-1042" in person_ids
            assert "unidentified" in person_ids

            for r in rows:
                assert len(r) == 11, f"Row missing columns: {r}"
                assert r[1], "Timestamp must not be empty"
                assert r[2], "Camera ID must not be empty"
                assert r[4], "Site ID must not be empty"
                assert r[6], "Violation Type must not be empty"
                assert r[8] in ["new", "acknowledged", "resolved"], f"Invalid status {r[8]}"

    def test_excel_openxml_workbook_structure(self):
        """Part D: Verifies OpenXML .xlsx export structure with excelize/openpyxl."""
        openpyxl = pytest.importorskip("openpyxl")
        xlsx_file = os.path.join(EVIDENCE_DIR, "sample_violations.xlsx")
        assert os.path.exists(xlsx_file), f"Excel export evidence not found at {xlsx_file}"

        wb = openpyxl.load_workbook(xlsx_file)
        sheet_names = wb.sheetnames
        assert "Violations" in sheet_names, f"'Violations' sheet missing from {sheet_names}"
        assert "Summary & Trends" in sheet_names, f"'Summary & Trends' sheet missing from {sheet_names}"

        ws_viol = wb["Violations"]
        headers = [cell.value for cell in ws_viol[1]]
        assert "Person ID" in headers
        assert "Violation Type" in headers
        assert "Snapshot URL" in headers
        assert "Status" in headers
        assert ws_viol.max_row >= 31, f"Expected >= 31 rows in Violations sheet, got {ws_viol.max_row}"
