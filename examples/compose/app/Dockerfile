FROM node:24-slim
WORKDIR /app
COPY package.json ./
RUN npm install --omit=dev
COPY app.ts ./
USER node
CMD ["node", "app.ts"]
