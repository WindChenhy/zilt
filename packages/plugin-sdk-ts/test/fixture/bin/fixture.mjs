#!/usr/bin/env node
// Test fixture using @zilt/plugin-sdk relative source (self-contained inside repo).
import { servePlugin } from '../../../src/index.mjs';

servePlugin({
  name: 'fixture-sdk',
  version: '0.1.0',
  tools: [
    {
      name: 'hello',
      description: 'echo name',
      inputSchema: { type: 'object', properties: { name: { type: 'string' } } },
      handler(args) {
        return { hello: args.name ?? 'world' };
      },
    },
    {
      name: 'readNote',
      handler(args, ctx) {
        return ctx.host.fs.readText({ scope: 'appData', path: args.path });
      },
    },
    {
      name: 'saveNote',
      async handler(args, ctx) {
        return ctx.host.fs.write({ scope: 'appData', path: args.path, data: args.text });
      },
    },
    {
      name: 'fetchBody',
      async handler(args, ctx) {
        const r = await ctx.host.http.get(args.url);
        return { status: r.status, text: r.text };
      },
    },
    {
      name: 'getTheme',
      async handler(_args, ctx) {
        const theme = await ctx.host.settings.get('theme');
        return { theme };
      },
    },
  ],
  onEvent(event, payload, ctx) {
    if (event === 'ping') ctx.emit('pongEvent', { echo: payload });
  },
});
