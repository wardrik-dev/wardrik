FROM python:3.13-slim
WORKDIR /app
ENV PYTHONUNBUFFERED=1
RUN pip install --no-cache-dir "wardrik>=0.1,<0.2"
COPY app.py ./
USER nobody
CMD ["python", "app.py"]
