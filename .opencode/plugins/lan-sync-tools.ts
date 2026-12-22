import { Plugin } from "@opencode/plugin"

const FLUTTER_BIN = "D:\\tools\\flutter\\bin"
const DART_BIN = "D:\\tools\\flutter\\bin\\cache\\dart-sdk\\bin"

type SearxResult = {
  url?: string
  title?: string
  content?: string
  snippet?: string
}

const SEARX_INSTANCES = [
  "https://searx.be",
  "https://search.inetol.net",
  "https://searx.tiekoetter.com",
]

/**
 * Проектный плагин LAN Sync:
 *  - добавляет Flutter/Dart в PATH каждой shell-команды (независимо от окружения);
 *  - регистрирует резервный веб-поиск `lan-sync-search` (публичные SearXNG)
 *    на случай недоступности основного провайдера TinyFish.
 */
export default Plugin.define({
  id: "lan-sync-tools",
  async setup(ctx) {
    await ctx.shell.hook("create.before", (event) => {
      const current =
        event.env.Path ?? event.env.PATH ?? process.env.Path ?? process.env.PATH ?? ""
      if (current.toLowerCase().includes(FLUTTER_BIN.toLowerCase())) {
        return
      }
      const prefix = `${FLUTTER_BIN};${DART_BIN}`
      const next = current ? `${prefix};${current}` : prefix
      event.env.PATH = next
      event.env.Path = next
    })

    await ctx.websearch.transform((editor) => {
      editor.add({
        id: "lan-sync-search",
        name: "SearXNG (LAN Sync fallback)",
        execute: async ({ query }, { signal }) => {
          let lastError: unknown = null
          for (const base of SEARX_INSTANCES) {
            try {
              const url = `${base}/search?q=${encodeURIComponent(query)}&format=json&language=ru-RU`
              const response = await fetch(url, {
                signal,
                headers: {
                  Accept: "application/json",
                  "User-Agent": "Mozilla/5.0 (compatible; LAN-Sync-OpenCode/2.1)",
                },
              })
              if (!response.ok) {
                throw new Error(`HTTP ${response.status}`)
              }
              const payload = (await response.json()) as { results?: SearxResult[] }
              const results = Array.isArray(payload.results) ? payload.results : []
              const mapped = results
                .slice(0, 12)
                .map((item) => ({
                  url: String(item.url ?? ""),
                  title: String(item.title ?? ""),
                  content: String(item.content ?? item.snippet ?? ""),
                  time: {},
                }))
                .filter((item) => item.url.length > 0)
              if (mapped.length > 0) {
                return mapped
              }
            } catch (error) {
              lastError = error
            }
          }
          throw new Error(`SearXNG search failed: ${String(lastError ?? "no results")}`)
        },
      })
    })
  },
})
