import { ManifestValidationError } from './errors.mjs';

export const PLATFORMS = ['windows', 'linux', 'macos'];
export const SANDBOX_VALUES = ['optional', 'required'];

/** 与 `src/zilt/plugin_manifest.zig` `validPluginName` 完全一致：小写字母开头，后接小写字母/数字/`-`，1..32。 */
export function validPluginName(name) {
  return typeof name === 'string' && /^[a-z][a-z0-9-]*$/.test(name) && name.length <= 32;
}

/** 命令 / 事件名：`[A-Za-z0-9_-]`，1..64。 */
export function validIdent(s) {
  return typeof s === 'string' && /^[A-Za-z0-9_-]{1,64}$/.test(s);
}

function isPlainObject(v) {
  return v !== null && typeof v === 'object' && !Array.isArray(v);
}

function validateSpecList(list, label, errors) {
  if (list === undefined) return;
  if (!Array.isArray(list)) {
    errors.push(`${label} must be an array`);
    return;
  }
  const seen = new Set();
  for (let i = 0; i < list.length; i++) {
    const item = list[i];
    const name = typeof item === 'string' ? item : (isPlainObject(item) ? item.name : undefined);
    if (!validIdent(name)) {
      errors.push(`${label}[${i}] has invalid name (expected [A-Za-z0-9_-]{1,64})`);
      continue;
    }
    if (typeof item === 'object') {
      if (label.endsWith('commands')) {
        if (item.input !== undefined && !isPlainObject(item.input)) errors.push(`${label}[${i}].input must be a JSON Schema object`);
        if (item.output !== undefined && !isPlainObject(item.output)) errors.push(`${label}[${i}].output must be a JSON Schema object`);
      } else if (item.payload !== undefined && !isPlainObject(item.payload)) {
        errors.push(`${label}[${i}].payload must be a JSON Schema object`);
      }
    }
    if (seen.has(name)) errors.push(`${label} duplicate name '${name}'`);
    seen.add(name);
  }
}

/** 校验 manifest 对象，返回 `{ ok, errors }`（规则对齐宿主 `plugin_manifest.parse`）。 */
export function validateManifest(m) {
  const errors = [];
  if (!isPlainObject(m)) return { ok: false, errors: ['manifest must be an object'] };

  if (!validPluginName(m.name)) errors.push(`name must match [a-z][a-z0-9-]* (<=32 chars), got ${JSON.stringify(m.name)}`);
  if (typeof m.version !== 'string' || m.version.trim().length === 0) errors.push('version must be a non-empty string');

  let platforms = m.platforms;
  if (platforms === undefined) platforms = [...PLATFORMS];
  if (!Array.isArray(platforms) || platforms.length === 0) {
    errors.push('platforms must be a non-empty array');
  } else {
    for (const p of platforms) {
      if (!PLATFORMS.includes(p)) errors.push(`unknown platform '${p}'`);
    }
    const unique = new Set(platforms);
    if (unique.size !== platforms.length) errors.push('platforms contains duplicates');
    if (m.entry !== undefined) {
      if (!isPlainObject(m.entry)) errors.push('entry must be an object');
      else {
        for (const p of unique) {
          const e = m.entry[p];
          if (typeof e !== 'string' || e.length === 0) errors.push(`entry.${p} is required for declared platform`);
          else if (e.startsWith('/') || /^[A-Za-z]:/.test(e) || e.split(/[\\/]/).includes('..')) {
            errors.push(`entry.${p} must be a relative path inside plugin dir`);
          }
        }
      }
    }
  }

  if (m.provides !== undefined) {
    if (!isPlainObject(m.provides)) errors.push('provides must be an object');
    else {
      validateSpecList(m.provides.commands, 'provides.commands', errors);
      validateSpecList(m.provides.events, 'provides.events', errors);
    }
  }
  if (m.subscribes !== undefined && !Array.isArray(m.subscribes)) errors.push('subscribes must be an array');
  if (m.sandbox !== undefined && !SANDBOX_VALUES.includes(m.sandbox)) {
    errors.push(`sandbox must be 'optional' or 'required', got ${JSON.stringify(m.sandbox)}`);
  }
  if (m.permissions !== undefined) {
    if (!isPlainObject(m.permissions)) errors.push('permissions must be an object');
    else {
      if (m.permissions.fs !== undefined) {
        if (!Array.isArray(m.permissions.fs)) errors.push('permissions.fs must be an array of scope globs');
        else for (const s of m.permissions.fs) if (typeof s !== 'string' || !s) errors.push('permissions.fs entries must be non-empty strings');
      }
      if (m.permissions.http !== undefined) {
        if (!Array.isArray(m.permissions.http)) errors.push('permissions.http must be an array of URL globs');
        else for (const s of m.permissions.http) if (typeof s !== 'string' || !s) errors.push('permissions.http entries must be non-empty strings');
      }
    }
  }
  if (m.contributes !== undefined) {
    if (!isPlainObject(m.contributes)) errors.push('contributes must be an object');
    else if (m.contributes.settings !== undefined && !isPlainObject(m.contributes.settings)) {
      errors.push('contributes.settings must be a JSON Schema object');
    }
  }
  return { ok: errors.length === 0, errors };
}

/** 类型化 identity 辅助：`export default defineManifest({...}) satisfies ZiltPluginManifest`。 */
export function defineManifest(m) {
  const { ok, errors } = validateManifest(m);
  if (!ok) throw new ManifestValidationError(errors);
  return m;
}

/**
 * 生成并校验 manifest。
 * - `commands` / `events` 支持字符串或 schema 对象（`{name, input, output}`）。
 * - 未显式给 `entry` 时默认 `bin/<name>.mjs`（各平台一致，宿主对 `.mjs` 直走 node）。
 */
export function buildManifest(spec) {
  if (!isPlainObject(spec)) throw new ManifestValidationError(['spec must be an object']);
  const name = spec.name;
  const platforms = spec.platforms ? [...spec.platforms] : [...PLATFORMS];
  const entryRel = spec.entryFile || `bin/${name}.mjs`;
  const entry = spec.entry || Object.fromEntries(platforms.map((p) => [p, entryRel]));

  const m = {
    name,
    version: spec.version || '0.1.0',
    description: spec.description || `${name} — Zilt plugin`,
    platforms,
    entry,
    provides: {
      commands: spec.commands || ['hello'],
      events: spec.events || [],
    },
    subscribes: spec.subscribes || [],
    sandbox: spec.sandbox || 'optional',
    permissions: spec.permissions || {},
  };
  if (spec.settingsSchema || spec.menus) {
    m.contributes = {};
    if (spec.settingsSchema) m.contributes.settings = spec.settingsSchema;
    if (spec.menus) m.contributes.menus = spec.menus;
  }
  if (m.subscribes.length === 0) delete m.subscribes;
  return defineManifest(m);
}
