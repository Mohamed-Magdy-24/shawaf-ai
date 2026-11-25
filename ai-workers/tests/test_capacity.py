from worker.capacity import derive_capacity, configured_capacity


def test_small_machine_stays_at_one():
    assert derive_capacity(1, 2000) == 1
    assert derive_capacity(4, 8000) == 1  # 3 usable cores / 2 = 1


def test_scales_with_cpu_and_ram():
    assert derive_capacity(16, 32000) == 7  # cpu: 15//2=7, ram: 30500//1500=20
    assert derive_capacity(64, 128000) == 31


def test_ram_can_be_the_limit():
    assert derive_capacity(32, 6000) == 3


def test_gpu_slots_raise_the_ceiling():
    assert derive_capacity(8, 64000, gpu_slots=12) == 12
    assert derive_capacity(8, 4000, gpu_slots=12) == 1  # still bounded by RAM


def test_configured_fixed_and_auto():
    assert configured_capacity({'WORKER_MAX_PIPELINES': '3'}) == 3
    assert configured_capacity({}) == 1
    assert configured_capacity({'WORKER_MAX_PIPELINES': 'auto'}) >= 1


def test_invalid_rejected():
    import pytest
    with pytest.raises(ValueError):
        configured_capacity({'WORKER_MAX_PIPELINES': '0'})
