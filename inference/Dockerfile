FROM python:3.12.16-slim-bookworm@sha256:1475c4f5b6bcb7d35e57661d6f5d7429ec4041275633c15f2b49350ac898276d

WORKDIR /opt/respeak
COPY requirements.lock .
RUN python -m pip --isolated --disable-pip-version-check --no-input install \
    --index-url https://pypi.org/simple --only-binary=:all: --require-hashes --no-cache-dir \
    -r requirements.lock && python -m pip check
COPY gateway.py .

USER 10001:10001
ENTRYPOINT ["python", "-B", "-m", "uvicorn", "gateway:app", "--lifespan", "on", "--no-access-log", "--no-proxy-headers"]
