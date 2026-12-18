FROM python:3.15-slim@sha256:b70a7fb3e60ceaf202ec9643be7d05cfddd334840ec58c54cda64242d743e41d

WORKDIR /app

RUN apt-get update && apt-get upgrade -y && apt-get install -y --no-install-recommends \
    ffmpeg \
    libgl1 \
    libglib2.0-0 \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/*

COPY requirements.txt .
# Slow-network hardening: long timeout, retries, and a BuildKit cache mount so a retried build
# resumes with the wheels it already downloaded. The cache is not part of the image.
RUN --mount=type=cache,target=/root/.cache/pip \
    pip install --default-timeout=300 --retries=10 -r requirements.txt

COPY worker/ ./worker/
COPY bench/capacity_probe.py ./bench/capacity_probe.py

ENV PYTHONUNBUFFERED=1
USER 10001:10001

CMD ["python", "-m", "worker.main"]
