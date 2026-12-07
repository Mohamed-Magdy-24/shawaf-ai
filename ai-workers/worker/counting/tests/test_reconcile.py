import unittest

from worker.counting.reconcile import (
    BAGS_CARTON_MISMATCH,
    BAGS_EXCEED_CAKES,
    NEGATIVE_WASTE,
    SKU_MIX_MISMATCH,
    UNKNOWN_SKU,
    ProductionSnapshot,
    Reconciler,
    normalise_sku,
)


def codes(result):
    return [a.code for a in result.alerts]


class ReconcilerTests(unittest.TestCase):
    def setUp(self):
        self.reconciler = Reconciler()

    def test_happy_path_single_sku(self):
        # 1000 cakes, 20 raw rejects -> 980 to packing; 960 bags + 20 packing
        # rejects; 24 Beef cartons x 40 = 960 bags. Everything ties out.
        result = self.reconciler.reconcile(
            ProductionSnapshot(
                raw_cakes=1000,
                raw_rejects=20,
                bags=960,
                packing_rejects=20,
                cartons_sealed=24,
                sku_mix={"Beef": 24},
            )
        )
        self.assertTrue(result.ok, result.alerts)
        self.assertEqual(result.alerts, [])
        self.assertEqual(result.cakes_available, 980)
        self.assertEqual(result.expected_bags_in_cartons, 960)
        self.assertEqual(result.unpacked_bags, 0)
        self.assertEqual(result.waste_by_stage, {"raw": 20, "packing": 20, "cartoning": 0})
        self.assertEqual(result.waste_total, 40)

    def test_tolerance_breach_raises_bags_carton_alert(self):
        # 24 Beef cartons expect 960 bags; only 900 were counted at packing.
        result = self.reconciler.reconcile(
            ProductionSnapshot(
                raw_cakes=1000,
                raw_rejects=20,
                bags=900,
                packing_rejects=20,
                cartons_sealed=24,
                sku_mix={"Beef": 24},
            )
        )
        self.assertFalse(result.ok)
        self.assertIn(BAGS_CARTON_MISMATCH, codes(result))
        alert = next(a for a in result.alerts if a.code == BAGS_CARTON_MISMATCH)
        self.assertEqual(alert.figures["expected_bags"], 960)
        self.assertEqual(alert.figures["discrepancy"], -60)

    def test_small_discrepancy_within_tolerance_is_ok(self):
        # 3 bags short of the 960 expectation: inside the default tolerance.
        result = self.reconciler.reconcile(
            ProductionSnapshot(
                raw_cakes=1000,
                raw_rejects=20,
                bags=957,
                packing_rejects=20,
                cartons_sealed=24,
                sku_mix={"Beef": 24},
            )
        )
        self.assertTrue(result.ok, result.alerts)

    def test_negative_waste_alert(self):
        # More bags out of packing than cakes that survived the raw stage.
        result = self.reconciler.reconcile(
            ProductionSnapshot(
                raw_cakes=1000,
                raw_rejects=20,
                bags=990,
                packing_rejects=0,
                cartons_sealed=0,
            )
        )
        self.assertFalse(result.ok)
        self.assertIn(NEGATIVE_WASTE, codes(result))
        self.assertIn(BAGS_EXCEED_CAKES, codes(result))

    def test_raw_rejects_exceeding_production_alert(self):
        result = self.reconciler.reconcile(
            ProductionSnapshot(
                raw_cakes=100,
                raw_rejects=130,
                bags=0,
                packing_rejects=0,
                cartons_sealed=0,
            )
        )
        self.assertFalse(result.ok)
        self.assertIn(NEGATIVE_WASTE, codes(result))

    def test_per_sku_mix(self):
        # 10 Beef (40) + 10 Supermi (48) = 880 bags expected.
        result = self.reconciler.reconcile(
            ProductionSnapshot(
                raw_cakes=920,
                raw_rejects=20,
                bags=880,
                packing_rejects=20,
                cartons_sealed=20,
                sku_mix={"Beef": 10, "Supermi": 10},
            )
        )
        self.assertTrue(result.ok, result.alerts)
        self.assertEqual(result.expected_bags_in_cartons, 880)

    def test_factory_table_values(self):
        # Jumbo 100 g = 40 and Fried Noodles 80 g = 40, factory-confirmed.
        result = self.reconciler.reconcile(
            ProductionSnapshot(
                raw_cakes=500,
                raw_rejects=0,
                bags=480,
                packing_rejects=20,
                cartons_sealed=12,
                sku_mix={"Jumbo 100 g": 6, "Fried Noodles 80 g": 6},
            )
        )
        self.assertTrue(result.ok, result.alerts)
        self.assertEqual(result.expected_bags_in_cartons, 480)

    def test_sku_mix_not_summing_to_cartons_sealed_alerts(self):
        result = self.reconciler.reconcile(
            ProductionSnapshot(
                raw_cakes=1000,
                raw_rejects=20,
                bags=800,
                packing_rejects=20,
                cartons_sealed=21,
                sku_mix={"Beef": 20},
            )
        )
        self.assertFalse(result.ok)
        self.assertIn(SKU_MIX_MISMATCH, codes(result))

    def test_unknown_sku_alerts_instead_of_guessing(self):
        result = self.reconciler.reconcile(
            ProductionSnapshot(
                raw_cakes=1000,
                raw_rejects=20,
                bags=800,
                packing_rejects=20,
                cartons_sealed=20,
                sku_mix={"Mystery Flavor": 20},
            )
        )
        self.assertFalse(result.ok)
        self.assertIsNone(result.expected_bags_in_cartons)

    def test_spaced_size_labels_resolve(self):
        # Regression: normalise_sku used to collapse only "100 g"/"80 g",
        # so spaced labels for the other factory sizes ("70 g", "56 g")
        # missed their aliases and raised false UNKNOWN_SKU alerts.
        self.assertEqual(normalise_sku("Beef 70 g"), "beef")
        self.assertEqual(normalise_sku("Supermi 56 g"), "supermi")
        self.assertEqual(normalise_sku("Jumbo 100 g"), "jumbo 100g")
        self.assertEqual(normalise_sku("Fried Noodles 80 g"), "fried noodles 80g")

    def test_beef_70g_spaced_label_no_unknown_sku(self):
        # "Beef 70 g" as an operator would type it: 24 cartons x 40 = 960.
        result = self.reconciler.reconcile(
            ProductionSnapshot(
                raw_cakes=1000,
                raw_rejects=20,
                bags=960,
                packing_rejects=20,
                cartons_sealed=24,
                sku_mix={"Beef 70 g": 24},
            )
        )
        self.assertNotIn(UNKNOWN_SKU, codes(result))
        self.assertTrue(result.ok, result.alerts)
        self.assertEqual(result.expected_bags_in_cartons, 960)

    def test_supermi_56g_spaced_label_no_unknown_sku(self):
        # "Supermi 56 g" as an operator would type it: 10 cartons x 48 = 480.
        result = self.reconciler.reconcile(
            ProductionSnapshot(
                raw_cakes=520,
                raw_rejects=20,
                bags=480,
                packing_rejects=20,
                cartons_sealed=10,
                sku_mix={"Supermi 56 g": 10},
            )
        )
        self.assertNotIn(UNKNOWN_SKU, codes(result))
        self.assertTrue(result.ok, result.alerts)
        self.assertEqual(result.expected_bags_in_cartons, 480)

    def test_negative_inputs_rejected(self):
        with self.assertRaises(ValueError):
            self.reconciler.reconcile(
                ProductionSnapshot(
                    raw_cakes=-1,
                    raw_rejects=0,
                    bags=0,
                    packing_rejects=0,
                    cartons_sealed=0,
                )
            )


if __name__ == "__main__":
    unittest.main()
