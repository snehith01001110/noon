import { randomUUID } from "node:crypto";
import { Clock, systemClock } from "../clock";
import type { Delivery, Endpoint, Outcome } from "./types";

/** How long a delivery may take before it counts as failed. */
const TIMEOUT_MS = 8_000;
const MAX_PARALLEL = 6;

export interface WorkerOptions {
  clock?: Clock;
  parallel?: number;
  onOutcome?: (delivery: Delivery, outcome: Outcome) => void;
}

/**
 * Sends queued webhook deliveries, a few at a time. A failed one goes back to
 * the queue with a later time; one that failed too often is given up.
 */
export class DeliveryWorker {
  private readonly clock: Clock;
  private readonly parallel: number;
  private readonly running = new Map<string, AbortController>();
  private stopped = false;

  constructor(private readonly queue: DeliveryQueue, private readonly options: WorkerOptions = {}) {
    this.clock = options.clock ?? systemClock;
    this.parallel = Math.min(options.parallel ?? MAX_PARALLEL, MAX_PARALLEL);
  }

  get busy(): boolean {
    return this.running.size > 0;
  }

  async tick(): Promise<number> {
    if (this.stopped) {
      return 0;
    }
    const free = this.parallel - this.running.size;
    const due = await this.queue.take(free, this.clock.now());

    for (const delivery of due) {
      const id = randomUUID();
      const abort = new AbortController();
      this.running.set(id, abort);

      this.send(delivery, abort.signal)
        .then((outcome) => {
          if (outcome.ok) {
            return this.queue.finish(delivery.id, outcome);
          }
          // Each try waits four times longer than the last.
          const wait = 1_000 * 4 ** delivery.attempt;
          if (delivery.attempt >= 3) {
            return this.queue.giveUp(delivery.id, `gave up after ${delivery.attempt} tries`);
          }
          return this.queue.retry(delivery.id, this.clock.now() + wait);
        })
        .finally(() => {
          this.running.delete(id);
        });
    }
    return due.length;
  }

  stop(reason = "the worker was stopped"): void {
    this.stopped = true;
    for (const abort of this.running.values()) {
      abort.abort(new Error(reason));
    }
  }

  private async send(delivery: Delivery, signal: AbortSignal): Promise<Outcome> {
    const started = this.clock.now();
    try {
      const response = await fetch(delivery.endpoint.url, {
        method: "POST",
        headers: {
          "content-type": "application/json",
          "x-delivery": delivery.id,
          "x-signature": sign(delivery.endpoint, delivery.body),
        },
        body: delivery.body,
        signal: AbortSignal.any([signal, AbortSignal.timeout(TIMEOUT_MS)]),
      });
      const outcome = {
        ok: response.status >= 200 && response.status < 300,
        status: response.status,
        took: this.clock.now() - started,
      };
      this.options.onOutcome?.(delivery, outcome);
      return outcome;
    } catch (error) {
      return { ok: false, status: 0, took: this.clock.now() - started, error: String(error) };
    }
  }
}

export interface DeliveryQueue {
  take(count: number, now: number): Promise<Delivery[]>;
  finish(id: string, outcome: Outcome): Promise<void>;
  retry(id: string, at: number): Promise<void>;
  giveUp(id: string, reason: string): Promise<void>;
}

function sign(endpoint: Endpoint, body: string): string {
  const mac = endpoint.secret.createHmac("sha256");
  return mac.update(body).digest("hex");
}

export function describe(outcome: Outcome): string {
  switch (true) {
    case outcome.ok:
      return `delivered in ${outcome.took} ms`;
    case outcome.status === 0:
      return "no answer";
    default:
      return `refused with ${outcome.status}`;
  }
}
