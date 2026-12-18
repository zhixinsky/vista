FROM node:26-bookworm-slim
WORKDIR /app
RUN npm install -g pnpm@10
COPY package.json pnpm-workspace.yaml pnpm-lock.yaml .npmrc ./
COPY apps/api/package.json apps/api/package.json
COPY apps/web/package.json apps/web/package.json
COPY packages/config/package.json packages/config/package.json
COPY packages/contracts/package.json packages/contracts/package.json
RUN pnpm install --frozen-lockfile
COPY . .
ENV API_PROXY_URL=http://api:8787
RUN pnpm --filter @carvista/web build
ENV NODE_ENV=production
EXPOSE 3000
CMD ["pnpm", "--filter", "@carvista/web", "start"]
