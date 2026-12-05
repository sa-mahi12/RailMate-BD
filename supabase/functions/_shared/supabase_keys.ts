// Supabase API-key resolver shared by every Edge Function.
//
// Supabase injects both the legacy keys (SUPABASE_ANON_KEY /
// SUPABASE_SERVICE_ROLE_KEY) and the modern dictionaries
// (SUPABASE_PUBLISHABLE_KEYS / SUPABASE_SECRET_KEYS) during the key migration.
// The modern values win. The legacy name is a temporary fallback only, so the
// functions keep working until the owner retires the legacy pair.
//
// Nothing here logs or returns a key to a client: callers use the values to
// construct their own server-side client. A missing value fails closed.

export type SupabaseEnv = {
  get(name: string): string | undefined;
};

export type SupabaseKeys = {
  url: string;
  publishableKey: string;
  secretKey: string;
};

export type SupabaseService = {
  url: string;
  secretKey: string;
};

function nonEmpty(value: string | undefined): string {
  return (value ?? "").trim();
}

/** Accepts a plain string or a small object form used by some dashboards. */
function keyFromValue(value: unknown): string {
  if (typeof value === "string") return value.trim();
  if (value && typeof value === "object") {
    const candidate = value as Record<string, unknown>;
    for (const name of ["key", "api_key", "value", "secret"]) {
      const found = candidate[name];
      if (typeof found === "string" && found.trim().length > 0) {
        return found.trim();
      }
    }
  }
  return "";
}

/**
 * Reads a key from the modern JSON dictionary first, then the singular modern
 * secret, then the legacy variable. Malformed JSON never falls through to a
 * privileged value by accident; it falls through to the documented chain.
 */
function readKey(
  env: SupabaseEnv,
  modernJson: string,
  modernSingle: string,
  legacy: string,
): string {
  const raw = nonEmpty(env.get(modernJson));
  if (raw) {
    try {
      const parsed: unknown = JSON.parse(raw);
      if (parsed && typeof parsed === "object") {
        const record = parsed as Record<string, unknown>;
        const preferred = keyFromValue(
          record.default ?? record.publishable ?? record.secret,
        );
        if (preferred) return preferred;
        for (const value of Object.values(record)) {
          const candidate = keyFromValue(value);
          if (candidate) return candidate;
        }
      }
    } catch {
      // Malformed dictionary: use the documented fallback chain below.
    }
  }
  return nonEmpty(env.get(modernSingle)) || nonEmpty(env.get(legacy));
}

export function resolveSupabaseUrl(env: SupabaseEnv = Deno.env): string {
  return nonEmpty(env.get("SUPABASE_URL"));
}

/** Publishable key: safe for a user-JWT client, never privileged. */
export function resolvePublishableKey(env: SupabaseEnv = Deno.env): string {
  return readKey(
    env,
    "SUPABASE_PUBLISHABLE_KEYS",
    "SUPABASE_PUBLISHABLE_KEY",
    "SUPABASE_ANON_KEY",
  );
}

/** Secret key: server-side only. Never send it to a client or log it. */
export function resolveSecretKey(env: SupabaseEnv = Deno.env): string {
  return readKey(
    env,
    "SUPABASE_SECRET_KEYS",
    "SUPABASE_SECRET_KEY",
    "SUPABASE_SERVICE_ROLE_KEY",
  );
}

/** Full pair for functions that verify a user JWT and then write. */
export function resolveSupabaseKeys(
  env: SupabaseEnv = Deno.env,
): SupabaseKeys | null {
  const url = resolveSupabaseUrl(env);
  const publishableKey = resolvePublishableKey(env);
  const secretKey = resolveSecretKey(env);
  if (!url || !publishableKey || !secretKey) return null;
  return { url, publishableKey, secretKey };
}

/** Service-only pair for the Telegram webhook (no user JWT involved). */
export function resolveSupabaseService(
  env: SupabaseEnv = Deno.env,
): SupabaseService | null {
  const url = resolveSupabaseUrl(env);
  const secretKey = resolveSecretKey(env);
  if (!url || !secretKey) return null;
  return { url, secretKey };
}
