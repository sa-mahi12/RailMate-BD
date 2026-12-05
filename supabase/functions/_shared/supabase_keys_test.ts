// Deno tests for the Supabase key resolver. Values here are obvious fakes.
import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import {
  resolvePublishableKey,
  resolveSecretKey,
  resolveSupabaseKeys,
  resolveSupabaseService,
  type SupabaseEnv,
} from "./supabase_keys.ts";

function env(values: Record<string, string>): SupabaseEnv {
  return { get: (name: string) => values[name] };
}

const BASE = {
  SUPABASE_URL: "https://project.supabase.co",
};

Deno.test("modern dictionaries win over legacy keys", () => {
  const e = env({
    ...BASE,
    SUPABASE_PUBLISHABLE_KEYS: JSON.stringify({
      default: "sb_publishable_new",
    }),
    SUPABASE_SECRET_KEYS: JSON.stringify({ default: "sb_secret_new" }),
    SUPABASE_ANON_KEY: "legacy-anon",
    SUPABASE_SERVICE_ROLE_KEY: "legacy-service",
  });
  assertEquals(resolvePublishableKey(e), "sb_publishable_new");
  assertEquals(resolveSecretKey(e), "sb_secret_new");
  assertEquals(resolveSupabaseKeys(e)?.publishableKey, "sb_publishable_new");
});

Deno.test("singular modern value beats the legacy name", () => {
  const e = env({
    ...BASE,
    SUPABASE_PUBLISHABLE_KEY: "sb_publishable_single",
    SUPABASE_SECRET_KEY: "sb_secret_single",
    SUPABASE_ANON_KEY: "legacy-anon",
    SUPABASE_SERVICE_ROLE_KEY: "legacy-service",
  });
  assertEquals(resolvePublishableKey(e), "sb_publishable_single");
  assertEquals(resolveSecretKey(e), "sb_secret_single");
});

Deno.test("legacy pair remains a documented temporary fallback", () => {
  const e = env({
    ...BASE,
    SUPABASE_ANON_KEY: "legacy-anon",
    SUPABASE_SERVICE_ROLE_KEY: "legacy-service",
  });
  assertEquals(resolvePublishableKey(e), "legacy-anon");
  assertEquals(resolveSecretKey(e), "legacy-service");
  assertEquals(resolveSupabaseService(e)?.secretKey, "legacy-service");
});

Deno.test("object entries and non-default names are accepted", () => {
  const e = env({
    ...BASE,
    SUPABASE_PUBLISHABLE_KEYS: JSON.stringify({
      secondary: { api_key: "sb_publishable_secondary" },
    }),
    SUPABASE_SECRET_KEYS: JSON.stringify({ secret: { key: "sb_secret_obj" } }),
  });
  assertEquals(resolvePublishableKey(e), "sb_publishable_secondary");
  assertEquals(resolveSecretKey(e), "sb_secret_obj");
});

Deno.test("malformed JSON falls back instead of throwing", () => {
  const e = env({
    ...BASE,
    SUPABASE_PUBLISHABLE_KEYS: "{not-json",
    SUPABASE_ANON_KEY: "legacy-anon",
    SUPABASE_SECRET_KEYS: "",
    SUPABASE_SERVICE_ROLE_KEY: "legacy-service",
  });
  assertEquals(resolvePublishableKey(e), "legacy-anon");
  assertEquals(resolveSecretKey(e), "legacy-service");
});

Deno.test("missing configuration fails closed", () => {
  assertEquals(resolveSupabaseKeys(env({ ...BASE })), null);
  assertEquals(resolveSupabaseService(env({ ...BASE })), null);
  assertEquals(
    resolveSupabaseKeys(env({
      SUPABASE_URL: "https://project.supabase.co",
      SUPABASE_ANON_KEY: "legacy-anon",
    })),
    null,
  );
  assertEquals(
    resolveSupabaseService(env({
      ...BASE,
      SUPABASE_PUBLISHABLE_KEY: "sb_publishable_only",
    })),
    null,
  );
});

Deno.test("whitespace-only values are treated as missing", () => {
  const e = env({
    SUPABASE_URL: "  ",
    SUPABASE_PUBLISHABLE_KEY: "  ",
    SUPABASE_SECRET_KEY: "  ",
  });
  assertEquals(resolveSupabaseKeys(e), null);
});
