FROM python:3.12-slim AS build
WORKDIR /build
COPY pyproject.toml MANIFEST.in _build.py README.md LICENSE COPYING requirements.lock ./
COPY engine ./engine
COPY apps/server ./apps/server
COPY resources/guides-fr.json resources/CC-BY-SA-4.0.txt resources/LEXICON-NOTICE.txt resources/lexicon-source.json ./resources/
RUN pip wheel --no-cache-dir --wheel-dir /wheels -r requirements.lock .

FROM python:3.12-slim
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 SILLAGE_DATA_DIR=/data
RUN useradd --create-home --uid 10001 sillage && mkdir /data && chown sillage /data
COPY --from=build /wheels /wheels
RUN pip install --no-cache-dir --no-index --find-links=/wheels sillage-server && rm -rf /wheels
USER sillage
WORKDIR /home/sillage
EXPOSE 8000
HEALTHCHECK --interval=30s --timeout=5s --start-period=15s CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/healthz', timeout=3)"
CMD ["sillage", "serve", "--host", "0.0.0.0", "--port", "8000"]
