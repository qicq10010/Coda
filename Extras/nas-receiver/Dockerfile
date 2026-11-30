FROM docker.m.daocloud.io/library/python:3.12-slim
# 国内拉取慢可在 docker-compose.yml 里改用镜像源，或 build 时加 --build-arg PIP_INDEX=https://pypi.tuna.tsinghua.edu.cn/simple
ARG PIP_INDEX=https://pypi.org/simple
RUN pip install --no-cache-dir -i ${PIP_INDEX} mutagen==1.47.0
WORKDIR /app
COPY server.py /app/server.py
ENV PYTHONUNBUFFERED=1 MUSIC_DIR=/music SUBDIR=Coda PORT=9600
EXPOSE 9600
CMD ["python", "/app/server.py"]
