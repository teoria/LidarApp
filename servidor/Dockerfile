FROM node:24-alpine
ENV NODE_ENV=production ENDERECO=0.0.0.0 BANCO=/dados/lidarapp.db
WORKDIR /app
COPY package.json ./
COPY src ./src
RUN mkdir /dados && chown node:node /dados
USER node
VOLUME /dados
EXPOSE 3000
HEALTHCHECK --interval=30s --timeout=5s CMD ["node", "-e", "fetch(`http://127.0.0.1:${process.env.PORTA || 3000}/saude`).then(r => process.exit(r.ok ? 0 : 1), () => process.exit(1))"]
CMD ["node", "--disable-warning=ExperimentalWarning", "src/servidor.js"]
