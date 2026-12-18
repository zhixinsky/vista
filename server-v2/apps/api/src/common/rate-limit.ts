import { Injectable } from "@nestjs/common";

@Injectable()
export class RateLimiter {
  private readonly hits = new Map<string, number[]>();

  limited(key: string, limit: number, windowSeconds: number): boolean {
    const current = Date.now() / 1000;
    const kept = (this.hits.get(key) ?? []).filter((item) => current - item < windowSeconds);
    if (kept.length >= limit) {
      this.hits.set(key, kept);
      return true;
    }
    kept.push(current);
    this.hits.set(key, kept);
    return false;
  }
}
