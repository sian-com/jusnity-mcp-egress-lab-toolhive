FROM python:3.12-alpine

# 4つのサービス（launcher・egress・wl-notes・wl-files）で同じイメージを使う。標準ライブラリだけで動く。
RUN adduser -D -H -u 10001 lab \
 && mkdir -p /app /var/log/lab \
 && chown lab:lab /var/log/lab

WORKDIR /app
COPY *.py /app/

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1

USER lab
