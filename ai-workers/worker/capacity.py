"""Pipeline capacity: a fixed number, or derived from the hardware the worker runs on."""
import os


def _cpu_count():
    try:
        return len(os.sched_getaffinity(0))
    except (AttributeError, OSError):
        return os.cpu_count() or 1


def _mem_total_mb():
    try:
        with open('/proc/meminfo') as f:
            for line in f:
                if line.startswith('MemTotal:'):
                    return int(line.split()[1]) // 1024
    except OSError:
        pass
    return 0


def derive_capacity(cpus, mem_mb, cores_per_pipeline=2.0, mb_per_pipeline=1500, reserve_cores=1, reserve_mb=1500, gpu_slots=0):
    """Cameras this machine can run at once: limited by CPU cores, RAM, or GPU slots, never below 1.

    Each pipeline is budgeted `cores_per_pipeline` cores and `mb_per_pipeline` MB, after the
    reserve kept for the database, API and OS. A GPU adds its configured slot count as the ceiling
    when it is the larger figure, so a bigger server raises the limit with no code change.
    """
    by_cpu = int(max(0, cpus - reserve_cores) // cores_per_pipeline)
    by_mem = int(max(0, mem_mb - reserve_mb) // mb_per_pipeline) if mem_mb else by_cpu
    cap = min(by_cpu, by_mem)
    if gpu_slots > 0:
        cap = max(cap, min(gpu_slots, by_mem))
    return max(1, cap)


def configured_capacity(env=os.environ):
    """WORKER_MAX_PIPELINES: a positive integer, or 'auto' to size from CPU, RAM and WORKER_GPU_SLOTS."""
    raw = (env.get('WORKER_MAX_PIPELINES') or '1').strip().lower()
    if raw == 'auto':
        return derive_capacity(
            _cpu_count(), _mem_total_mb(),
            cores_per_pipeline=float(env.get('WORKER_CORES_PER_PIPELINE', '2')),
            mb_per_pipeline=int(env.get('WORKER_MB_PER_PIPELINE', '1500')),
            gpu_slots=int(env.get('WORKER_GPU_SLOTS', '0')),
        )
    value = int(raw)
    if value < 1:
        raise ValueError('WORKER_MAX_PIPELINES must be positive or auto')
    return value
