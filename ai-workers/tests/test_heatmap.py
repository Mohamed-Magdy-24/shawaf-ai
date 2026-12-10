from worker.heatmap import GRID_H, GRID_W, HeatmapAccumulator
from worker.zone_timers import ZoneActivityReporter


def test_counts_places_in_grid_cells_and_clamps_edges():
    h = HeatmapAccumulator(flush_every_sec=10)
    h.add(0.0, [(0.0, 0.0), (1.0, 1.0), (0.5, 0.5), (0.5, 0.5), (-3, 9)])
    assert h.take(5.0) is None  # too soon
    out = h.take(11.0)
    cells = {(c["x"], c["y"]): c["hits"] for c in out["cells"]}
    assert cells[(0, 0)] == 1 and cells[(GRID_W - 1, GRID_H - 1)] == 1 and cells[(GRID_W // 2, GRID_H // 2)] == 2
    assert cells[(0, GRID_H - 1)] == 1  # clamped, never dropped or out of range
    assert out["frames"] == 1 and sum(cells.values()) == 5
    assert h.take(30.0) is None  # nothing new: nothing sent


def test_nobody_in_view_sends_nothing_and_force_flushes_on_stop():
    h = HeatmapAccumulator()
    h.add(0.0, [])
    assert h.take(100.0) is None
    h.add(1.0, [(0.2, 0.2)])
    assert h.take(1.5, force=True)["cells"][0]["hits"] == 1


def test_payload_goes_to_heatmap_path_with_late_site():
    sent = []
    r = ZoneActivityReporter("http://x", "tok", lambda: "s-9", post=lambda u, t, p: sent.append((u, p)), path="/api/v1/edge/heatmap", autostart=False)
    r.submit_payload({"camera_id": "c", "cells": []})
    r.flush()  # the background pass, driven explicitly here
    assert sent[0][0] == "http://x/api/v1/edge/heatmap" and sent[0][1]["site_id"] == "s-9"
