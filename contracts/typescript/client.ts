import createClient from "openapi-fetch";
import type { paths } from "./schema.js";

export function createWorkbenchClient(baseUrl: string) {
  return createClient<paths>({ baseUrl, credentials: "include" });
}
