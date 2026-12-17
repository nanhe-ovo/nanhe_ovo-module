/* 南何ovo · 线程 — WebUI 桥接适配层（独立线程模块 nanhe_ovo_thread，非 KernelSU 官方库）。
 * 后端只暴露线程相关命令：status / apps / threadrules / thread on|off / threadrule PKG PRESET。 */
(function (root, factory) {
  const api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  else root.NanheThreadCore = api;
})(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  'use strict';
  const CONTROL = '/data/adb/modules/nanhe_ovo_thread/script/control.sh';
  const PRESETS = ['ui', 'game', 'bg', 'full', 'delete'];
  let sequence = 0;

  function quote(value) { return "'" + String(value).replace(/'/g, "'\\''") + "'"; }
  // 与 thread-module/script/control.sh 的 valid_package 同一条正则（每段以字母或下划线开头）
  function validPackage(value) { return typeof value === 'string' && value.length <= 255 && /^[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)+$/.test(value); }

  function command(action, args) {
    args = args || [];
    const base = 'sh ' + quote(CONTROL) + ' ';
    if (['status', 'apps', 'threadrules'].includes(action) && args.length === 0) return base + action;
    if (action === 'thread' && args.length === 1) {
      if (!['on', 'off'].includes(args[0])) throw new Error('拒绝无效的线程开关参数');
      return base + 'thread ' + args[0];
    }
    if (action === 'threadrule' && args.length === 2) {
      if (!validPackage(args[0]) || args[0] === '*' || args[0] === '-') throw new Error('拒绝无效的包名');
      if (!PRESETS.includes(args[1])) throw new Error('拒绝无效的线程预设');
      return base + 'threadrule ' + quote(args[0]) + ' ' + args[1];
    }
    throw new Error('拒绝无效的控制参数');
  }

  // 原生签名：ksu.exec(command, JSON.stringify(options), callbackName)。
  function exec(host, cmd, timeoutMs) {
    return new Promise((resolve, reject) => {
      if (!host.ksu || typeof host.ksu.exec !== 'function') return reject(new Error('未发现兼容的 KernelSU callback 桥接'));
      const name = '__nanhe_thread_' + Date.now() + '_' + sequence++;
      let timer;
      const cleanup = () => { clearTimeout(timer); try { delete host[name]; } catch (_) { host[name] = undefined; } };
      host[name] = (errno, stdout, stderr) => {
        cleanup();
        const code = Number(errno);
        if (!Number.isFinite(code) || code !== 0) {
          const error = new Error('执行失败（退出码 ' + String(errno) + '）\n' + String(stderr || stdout || '后端未提供错误详情').trim());
          error.errno = errno;
          reject(error);
        } else resolve({ errno: code, stdout: String(stdout || ''), stderr: String(stderr || '') });
      };
      timer = setTimeout(() => { cleanup(); reject(new Error('桥接响应超时，执行结果未知。请刷新核实后再操作。')); }, timeoutMs || 25000);
      try { host.ksu.exec(cmd, JSON.stringify({}), name); }
      catch (error) { cleanup(); reject(error); }
    });
  }

  // status：`info<TAB>键<TAB>值` 与结尾 `ok<TAB>status`
  function parseStatus(text) {
    const info = Object.create(null);
    String(text).split(/\r?\n/).filter(Boolean).forEach(line => {
      const p = line.split('\t');
      if (p[0] === 'info' && p.length >= 2) info[p[1]] = p.slice(2).join('\t');
    });
    return { info };
  }

  // 线程规则：块头注释 "# nanhe_threadrule pkg=<包名> preset=<预设>"，预设名与包名都做白名单校验。
  function parseThreadRules(text) {
    const rules = Object.create(null);
    String(text).split(/\r?\n/).forEach(line => {
      const m = line.match(/^#\s*nanhe_threadrule\s+pkg=(\S+)\s+preset=(\S+)/);
      if (!m) return;
      if (validPackage(m[1]) && ['ui', 'game', 'bg', 'full'].includes(m[2])) rules[m[1]] = m[2];
    });
    return rules;
  }

  // 应用清单：`包名<TAB>名称<TAB>game|custom|app`；未安装的手动添加包（custom）后端也会补在末尾。
  function parseApps(text) {
    const out = [], seen = new Set();
    String(text).split(/\r?\n/).forEach(line => {
      const raw = line.replace(/\r$/, '');
      if (!raw.trim()) return;
      const cols = raw.split('\t');
      const pkg = (cols[0] || '').trim();
      if (!validPackage(pkg) || seen.has(pkg)) return;
      seen.add(pkg);
      const tag = (cols[2] || '').trim();
      const name = (cols[1] || '').trim() || pkg;
      out.push({ pkg, name, game: tag === 'game' || tag === 'custom', custom: tag === 'custom' });
    });
    return out.sort((a, b) => (a.game === b.game ? a.name.localeCompare(b.name, 'zh-CN') : a.game ? -1 : 1));
  }

  return { CONTROL, PRESETS, command, exec, parseStatus, parseThreadRules, parseApps, validPackage };
});