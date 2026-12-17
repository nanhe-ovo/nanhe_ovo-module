(function () {
  'use strict';
  const C = window.NanheThreadCore;
  const $ = id => document.getElementById(id);
  // 线程预设展示文案；delete 为「不绑定」。
  const THREAD_PRESETS = {
    ui: ['界面', '渲染上大核，其余小中核'],
    game: ['游戏', '主线程双大核，渲染跨大核，IO 隔离'],
    bg: ['后台', '整包压小核省电'],
    full: ['全核', '放开全部核心'],
    delete: ['不绑定', '删除该应用的线程规则'],
  };
  const MODE_NAMES = { powersave: '省电', balance: '均衡', performance: '性能', fast: '极速', crazy: '超频' };
  const DEMO_STATUS = [
    'info\tversion\tv1.0.0', 'info\tthread\t未运行', 'info\tthread_manage\ton',
    'info\tthread_profile\tbalance', 'info\tmode\tbalance', 'info\tmain_module\t未安装',
    'info\tmain_module_version\tnone', 'info\tengine\tAppOptR', 'ok\tstatus',
  ].join('\n');
  // 演示用的线程规则：结构与后端 threadrules 输出一致（块头注释 + 规则块）。
  const DEMO_THREAD = '# nanhe_threadrule pkg=com.example.game preset=game\ncom.example.game=p-core {\n\tUnityMain=hp2-core\n\tRenderThread*=p-core\n\tFAsyncLoading=e-core,p-core\n\tAudioTrack=e-core\n}\n';
  const DEMO_APPS = [
    'com.tencent.tmgp.sgame\t王者荣耀\tgame', 'com.miHoYo.Yuanshen\t原神\tgame',
    'com.example.myplay\t手动添加的示例游戏\tcustom', 'com.example.reader\t示例阅读\tapp',
  ].join('\n');
  const state = {
    live: false, demo: true, busy: false, confirming: false,
    status: C.parseStatus(DEMO_STATUS), apps: [], threadrules: Object.create(null), limit: 60,
  };

  function el(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  }
  function notice(text, error) {
    $('notice-text').textContent = text;
    $('notice').classList.toggle('error', !!error);
    $('notice').hidden = false;
  }
  function setBusy(value) {
    state.busy = value;
    document.body.classList.toggle('busy', value);
    $('refresh').disabled = value || state.confirming;
    $('thread-switch').disabled = value || state.confirming || !state.live;
    document.querySelectorAll('[data-write]').forEach(n => {
      n.disabled = value || state.confirming || !state.live;
    });
  }
  function connection(text) { $('connection-text').textContent = text; $('connection').classList.toggle('live', state.live); }
  function modeName(mode) { return MODE_NAMES[mode] || mode || '未设置'; }
  // 线程运行状态：thread_manage=off 表示用户关闭；thread=运行中/未运行/已关闭。
  function threadOn() { return state.status.info.thread_manage !== 'off'; }
  function threadRunning() { return state.live && state.status.info.thread === '运行中'; }

  function demo() {
    state.live = false; state.demo = true;
    state.status = C.parseStatus(DEMO_STATUS);
    state.apps = C.parseApps(DEMO_APPS);
    state.threadrules = C.parseThreadRules(DEMO_THREAD);
  }

  async function readBackend() {
    const root = await C.exec(window, 'id -u');
    if (root.stdout.trim() !== '0') throw new Error('后端权限不足（uid 不是 0）');
    const status = await C.exec(window, C.command('status'));
    if (!status.stdout.trim()) throw new Error('线程后端未返回状态');
    const parsed = C.parseStatus(status.stdout);
    if (!Object.keys(parsed.info).length) throw new Error('线程状态格式不匹配');
    state.status = parsed;
    const warnings = status.stderr.trim() ? [status.stderr.trim()] : [];
    let apps = null, th = null;
    try { apps = await C.exec(window, C.command('apps')); }
    catch (error) { warnings.push('应用清单读取失败：' + error.message); }
    try { th = await C.exec(window, C.command('threadrules')); }
    catch (error) { warnings.push('线程规则读取失败：' + error.message); }
    state.apps = apps ? C.parseApps(apps.stdout) : [];
    if (apps && apps.stderr.trim()) warnings.push(apps.stderr.trim());
    state.threadrules = th ? C.parseThreadRules(th.stdout) : Object.create(null);
    if (th && th.stderr.trim()) warnings.push(th.stderr.trim());
    state.live = true; state.demo = false;
    if (warnings.length) notice('后端提示：\n' + warnings.join('\n'), false);
    connection('线程模块后端已连接 · 本地 callback 桥接');
    $('last-update').textContent = new Date().toLocaleTimeString('zh-CN', { hour12: false });
  }

  async function refresh() {
    if (state.busy || state.confirming) return;
    setBusy(true); connection('正在读取线程状态…');
    try { await readBackend(); }
    catch (error) {
      demo(); connection('只读演示 · 未连接真实设备');
      notice('无法读取真实设备，已进入只读演示，演示值不代表当前设备。\n' + error.message, true);
      $('last-update').textContent = '只读演示数据';
    }
    finally { render(); setBusy(false); }
  }

  function confirmAction(title, message) {
    return new Promise(resolve => {
      const dialog = $('confirm-dialog');
      $('confirm-title').textContent = title;
      $('confirm-message').textContent = message;
      dialog.returnValue = 'cancel';
      dialog.addEventListener('close', () => resolve(dialog.returnValue === 'confirm'), { once: true });
      if (typeof dialog.showModal === 'function') dialog.showModal();
      else { notice('当前 WebView 不支持安全确认对话框，已阻止写入。请更新管理器。', true); resolve(false); }
    });
  }

  async function mutate(title, description, action, args) {
    if (!state.live || state.busy || state.confirming) return false;
    state.confirming = true; setBusy(false);
    let accepted = false;
    try { accepted = await confirmAction(title, description); }
    finally { state.confirming = false; setBusy(false); }
    if (!accepted) return false;
    setBusy(true);
    let succeeded = false;
    try {
      const result = await C.exec(window, C.command(action, args));
      succeeded = true;
      await readBackend();
      notice('线程后端已执行，状态已重新读取。' + (result.stderr.trim() ? '\n后端提示：' + result.stderr.trim() : ''), false);
      return true;
    } catch (error) {
      notice((succeeded ? '命令已返回成功，但状态刷新失败；请刷新核实，勿重复提交。\n' : '操作未确认成功，请检查后端状态。\n') + error.message, true);
      state.live = false;
      connection('写入已暂停 · 请刷新核实真实状态');
      return false;
    } finally { render(); setBusy(false); }
  }

  function kv(label, value) {
    const row = el('div', 'kv');
    row.append(el('dt', 'k', label), el('dd', 'v', value));
    return row;
  }

  function renderStatus() {
    const info = state.status.info;
    const running = threadRunning();
    const card = $('status-card');
    card.dataset.state = state.demo ? 'demo' : running ? 'run' : 'idle';
    $('status-tag').textContent = state.demo ? '演示' : running ? '运行中' : (threadOn() ? '未运行' : '已关闭');
    $('thread-heading').textContent = state.demo ? '只读演示' : running ? '线程调度中' : (threadOn() ? '线程待机' : '线程已关闭');
    $('status-module').textContent = state.demo ? '演示数据 · 未连接设备'
      : 'AppOptR 引擎：' + (info.engine || '未知') + ' · 主模块：' + (info.main_module || '未知');
    $('mode-badge').textContent = '当前档位 ' + modeName(info.thread_profile && info.thread_profile !== 'none' ? info.thread_profile : info.mode);
    $('status-version').textContent = info.version || 'v-';
    $('thread-switch').setAttribute('aria-checked', String(threadOn()));
  }

  function renderInfo() {
    const info = state.status.info;
    const holder = $('thread-info');
    holder.replaceChildren();
    const main = info.main_module || '未知';
    const rows = [
      ['线程状态', info.thread === '运行中' ? '运行中（AppOptR 守护进程在线）' : info.thread === '已关闭' ? '已关闭（用户开关关闭）' : '未运行（开关已开，守护进程未启动）'],
      ['线程开关', threadOn() ? '开启' : '关闭'],
      ['线程档位', info.thread_profile && info.thread_profile !== 'none' ? modeName(info.thread_profile) + '（' + info.thread_profile + '）' : '未生成 active.conf'],
      ['跟随性能模式', modeName(info.mode) + '（' + (info.mode || '-') + '）'],
      ['主模块', main === '已安装' ? '已安装 · ' + (info.main_module_version || 'unknown') : main === '未安装' ? '未安装（档位回退 performance）' : main],
      ['线程引擎', info.engine === 'AppOptR' ? 'AppOptR（可执行）' : (info.engine || '未知')],
      ['模块版本', info.version || '-'],
      ['已绑定应用', Object.keys(state.threadrules).length + ' 个'],
    ];
    rows.forEach(([k, v]) => holder.append(kv(k, v)));
  }

  function presetMeta(key) { return THREAD_PRESETS[key] || [key, '']; }

  function threadRow(pkg, name, isGame, custom) {
    const row = el('div', 'rule-row');
    const heading = el('div', 'rule-title');
    heading.append(el('span', 'app-avatar', String(name || pkg).slice(0, 1).toUpperCase()));
    const text = el('div');
    text.append(el('h3', '', name || pkg), el('p', '', pkg));
    const current = state.threadrules[pkg];
    const tag = el('small', 'rule-tag', custom ? '手动添加' : isGame ? '游戏' : '应用');
    text.append(tag);
    if (current) text.append(el('small', 'rule-tag', '线程：' + presetMeta(current)[0]));
    heading.append(text);
    row.append(heading);
    const controls = el('div', 'rule-controls');
    const select = el('select');
    select.dataset.write = '';
    select.setAttribute('aria-label', pkg + ' 线程绑定预设');
    Object.keys(THREAD_PRESETS).forEach(key => {
      const option = el('option', '', THREAD_PRESETS[key][0]);
      option.value = key;
      select.append(option);
    });
    select.value = state.threadrules[pkg] || 'delete';
    const save = el('button', 'primary-button', '保存');
    save.type = 'button'; save.dataset.write = '';
    save.addEventListener('click', () => {
      if (!select.value) { notice('没有可用的线程预设。', true); return; }
      const meta = presetMeta(select.value);
      if (select.value === 'delete') {
        mutate('解除线程绑定？', pkg + '\n删除该应用的线程规则，恢复为跟随全局档位。', 'threadrule', [pkg, 'delete']);
      } else {
        mutate('绑定线程预设？', pkg + '\n线程预设「' + meta[0] + '」：' + meta[1] + '。\n预设由 AppOptR 引擎按本机拓扑实时解析（语义核 e/p/hp/hp2-core），保存后立即生效。\n三角洲行动等 ACE 反作弊游戏会自动跳过 cpuset/线程绑定，并在页面提示原因，避免启动闪退。', 'threadrule', [pkg, select.value]);
      }
    });
    controls.append(select, save);
    row.append(controls);
    return row;
  }

  function renderApps() {
    const query = $('app-search').value.trim().toLowerCase();
    const entries = state.apps
      .filter(a => !query || a.pkg.toLowerCase().includes(query) || a.name.toLowerCase().includes(query))
      .sort((a, b) => (a.game === b.game ? a.name.localeCompare(b.name, 'zh-CN') : a.game ? -1 : 1));
    const games = state.apps.filter(a => a.game).length;
    $('app-count').textContent = games + ' 款游戏'
      + (state.apps.length - games ? ' · ' + (state.apps.length - games) + ' 个其他应用' : '')
      + (state.demo ? ' · 演示' : state.live ? '' : ' · 上次读取');
    const list = $('app-list');
    list.replaceChildren();
    entries.slice(0, state.limit).forEach(e => list.append(threadRow(e.pkg, e.name, e.game, e.custom)));
    if (!entries.length) list.append(el('p', 'empty', query ? '未找到匹配的应用' : '没有可设置线程预设的应用'));
  }

  function render() {
    renderStatus();
    renderInfo();
    renderApps();
  }

  $('refresh').addEventListener('click', refresh);
  $('app-search').addEventListener('input', renderApps);
  $('dismiss-notice').addEventListener('click', () => { $('notice').hidden = true; });
  $('thread-switch').addEventListener('click', () => {
    const next = !threadOn();
    mutate(next ? '开启线程引擎？' : '关闭线程引擎？',
      next
        ? '写入开关文件并启动 AppOptR 守护进程：按主模块当前性能模式加载线程档位，并应用已保存的单应用线程绑定，立即生效。'
        : '停止 AppOptR 守护进程并清理 cpuset 分组；此后线程位置完全交给系统，重启后也不会自动启动。',
      'thread', [next ? 'on' : 'off']);
  });

  let theme;
  try { theme = localStorage.getItem('nanhe-theme'); } catch (_) { /* WebView 可能禁止存储 */ }
  if (!['light', 'dark'].includes(theme)) theme = window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
  function applyTheme() {
    document.documentElement.dataset.theme = theme;
    $('theme-toggle').setAttribute('aria-label', theme === 'dark' ? '切换浅色主题' : '切换深色主题');
  }
  applyTheme();
  $('theme-toggle').addEventListener('click', () => {
    theme = theme === 'dark' ? 'light' : 'dark';
    applyTheme();
    try { localStorage.setItem('nanhe-theme', theme); } catch (_) {}
  });

  // 首次进入：先演示渲染，再尝试连接真实后端。
  render();
  refresh();
})();