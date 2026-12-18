import type { Prisma } from "@prisma/client";

export const DEFAULT_SERIES_NAMES = ["默认系列", "默认"];

export function findDefaultSeries(db: Prisma.TransactionClient, parentId: string) {
  return db.galleryCategory.findFirst({
    where: {
      parentId, seriesOwner: { is: null },
      OR: [{ id: "series-default-" + parentId }, { title: { in: DEFAULT_SERIES_NAMES } }],
    },
    orderBy: [{ sortOrder: "asc" }, { id: "asc" }],
  });
}

export async function ensureDefaultSeries(db: Prisma.TransactionClient, parentId: string) {
  return await findDefaultSeries(db, parentId) ?? await db.galleryCategory.upsert({
    where: { id: "series-default-" + parentId },
    create: {
      id: "series-default-" + parentId, parentId, title: "默认系列", kind: "catalog",
      sortOrder: 0, published: 1, hidden: 0,
    },
    update: {},
  });
}
