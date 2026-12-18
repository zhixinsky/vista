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
ENV DATABASE_URL=file:/data/carvista.sqlite
ENV PRISMA_ENGINES_MIRROR=https://registry.npmmirror.com/-/binary/prisma
RUN pnpm --filter @carvista/config build && pnpm --filter @carvista/contracts build && pnpm --filter @carvista/api build
ENV NODE_ENV=production
EXPOSE 8787
CMD ["node", "apps/api/dist/main.js"]
