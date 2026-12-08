/* Catálogo UACF 17 ↔ Capivara Estoque
   - Só LÊ o estoque: cadastro de produtos (documento compartilhado app_kv, de preferência a cópia que o próprio
     Capivara já guarda neste navegador no IndexedDB "almox-doc") e saldos (tabela saldos_estoque da obra escolhida).
   - Vínculo: o código Ciber da peça está no campo "fab" (códigos do fabricante) do produto.
   - "Requisitar no Capivara" deixa a lista em localStorage e abre o sistema (../index.html), que monta o carrinho
     da Solicitação e segue o fluxo normal (aprovação, compra do que faltar, separação). Nada é gravado daqui.
   - Usa a mesma sessão do Capivara (mesma origem do GitHub Pages): quem está logado lá já entra aqui. */
(() => {
  const SUPABASE_URL = 'https://qjmqburjyqlgwjihvlgp.supabase.co';
  const SUPABASE_ANON_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InFqbXFidXJqeXFsZ3dqaWh2bGdwIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODg4NzU0NzIsImV4cCI6MjEwNDQ1MTQ3Mn0.cOdmVw3W0HCilACqZIVFMCwsr6zxA0g_3CreKIuk9kw';
  const SUPABASE_JS = 'https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.117.1/dist/umd/supabase.min.js';
  const DOC_KEY = 'controle-estoque-obras-v1';
  const PEDIDO_KEY = 'capivara.catalogo.pedido.v1';
  const OBRA_CAP_KEY = 'estoque_obra_atual_v1';   // obra escolhida no Capivara (texto puro)
  const OBRA_KEY = 'uacf.cap.obra';
  const GRUPO = 'Usina UACF 17';
  const APP = '../index.html';

  const $ = (s) => document.querySelector(s);
  const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const numf = (n) => (Math.round((Number(n) || 0) * 100) / 100).toLocaleString('pt-BR');
  const lsGet = (k, d) => { try { const v = localStorage.getItem(k); return v == null ? d : JSON.parse(v); } catch (e) { return d; } };

  const RECARREGAR_KEY = 'uacf.cap.recarregar';  // voltou de um cadastro: lê o cadastro do banco, não da cópia local
  let sb = null, logado = false, estado = 'carregando', msg = '', podeCad = false;
  let obras = [], obra = '', byFab = new Map(), byCode = new Map(), saldo = new Map(), saldoOk = false;

  const css = document.createElement('style');
  css.textContent = `
.capb{display:inline-block;font-size:12px;line-height:1.2;padding:3px 7px;border-radius:999px;white-space:nowrap;margin:2px 6px 2px 0;vertical-align:middle;border:1px solid transparent}
.capb.ok{background:light-dark(#e3f4e8,#173222);color:light-dark(#17663a,#8fd8a8);border-color:light-dark(#b8e1c5,#24533a)}
.capb.zero{background:var(--panel);color:var(--mute);border-color:var(--line)}
.capb.none{background:transparent;color:var(--mute);border:1px dashed var(--line)}
.capbox{border:1px solid var(--line);border-radius:8px;padding:10px 12px;margin-bottom:12px;background:var(--panel)}
.capbox select{width:100%;height:42px;border:1px solid var(--line);border-radius:6px;background:var(--bg);padding:0 8px;margin:4px 0 8px}
.capbox .btn{width:100%}
.capbox a{color:var(--or)}
button.capb.none{cursor:pointer;font:inherit;font-size:12px;color:var(--or);border-color:var(--or)}
button.capb.none:hover{background:var(--or2)}`;
  document.head.appendChild(css);

  function fabList(p) { return p && p.fab ? String(p.fab).split(/[\s,;|]+/).map((x) => x.trim().toUpperCase()).filter(Boolean) : []; }
  function indexar(doc) {
    byFab = new Map(); byCode = new Map();
    for (const p of (doc && doc.products) || []) { byCode.set(String(p.code).trim().toUpperCase(), p); if (p.aux) byCode.set(String(p.aux).trim().toUpperCase(), p); }
    for (const p of (doc && doc.products) || []) for (const f of fabList(p)) {
      const ja = byFab.get(f);
      // código Ciber é curto e pode coincidir com o de outro fabricante: prefere o produto da usina
      const daUsina = (x) => x.grupo === GRUPO || /ciber|uacf/i.test((x.ref || '') + ' ' + (x.desc || ''));
      if (!ja || (!daUsina(ja) && daUsina(p))) byFab.set(f, p);
    }
    obras = ((doc && doc.obras) || []).filter((o) => o && o.id).map((o) => ({ id: o.id, nome: o.nome || o.id }));
    obras.sort((a, b) => String(a.nome).localeCompare(String(b.nome), 'pt-BR'));
  }
  // busca por foto: etiqueta do Capivara (código de barras do produto) → códigos Ciber desse produto
  window.CapivaraEstoque = { produto(code) { const p = byCode.get(String(code || '').trim().toUpperCase()); return p ? { code: p.code, desc: p.desc, fab: fabList(p) } : null; } };
  const prod = (code) => byFab.get(String(code || '').trim().toUpperCase()) || null;

  function lerDocLocal() {
    return new Promise((ok) => {
      try {
        const rq = indexedDB.open('almox-doc', 1);
        rq.onupgradeneeded = () => { try { rq.result.createObjectStore('kv'); } catch (e) {} };
        rq.onerror = () => ok(null);
        rq.onsuccess = () => {
          const db = rq.result;
          try {
            const g = db.transaction('kv', 'readonly').objectStore('kv').get(DOC_KEY);
            g.onsuccess = () => { db.close(); try { ok(g.result && g.result.json ? JSON.parse(g.result.json) : null); } catch (e) { ok(null); } };
            g.onerror = () => { db.close(); ok(null); };
          } catch (e) { db.close(); ok(null); }
        };
      } catch (e) { ok(null); }
    });
  }
  async function lerDoc(forcar) {
    if (!forcar) { const d = await lerDocLocal(); if (d && d.products) return d; }
    // sem cópia neste aparelho (ou "Atualizar"): baixa o documento (≈1 MB) uma vez
    const { data, error } = await sb.from('app_kv').select('value').eq('key', DOC_KEY).maybeSingle();
    if (error) throw error;
    return data ? data.value : null;
  }
  async function carregarSaldos() {
    saldo = new Map(); saldoOk = false;
    const codes = [...new Set([...byFab.values()].map((p) => String(p.code)))];
    if (!obra || !codes.length) { saldoOk = true; return; }
    for (let i = 0; i < codes.length; i += 150) {
      const { data, error } = await sb.from('saldos_estoque').select('code,saldo').eq('obra_id', obra).in('code', codes.slice(i, i + 150));
      if (error) throw error;
      (data || []).forEach((r) => saldo.set(String(r.code), (saldo.get(String(r.code)) || 0) + (Number(r.saldo) || 0)));
    }
    saldoOk = true;
  }

  function badge(code, ctx) {
    if (!logado || estado !== 'ok') return '';
    const p = prod(code);
    if (!p) return podeCad && ctx
      ? `<button type="button" class="capb none" data-capcad="${esc(ctx)}" title="Peça sem cadastro no Capivara Estoque: cadastrar agora">＋ Cadastrar</button>`
      : `<span class="capb none" title="Peça ainda sem cadastro no Capivara Estoque">sem cadastro</span>`;
    const s = saldo.get(String(p.code)) || 0;
    const t = `${p.desc} · cód. ${p.code}`;
    return s > 0 ? `<span class="capb ok" title="${esc(t)}">${numf(s)} ${esc(p.unit || '')} em estoque</span>`
      : `<span class="capb zero" title="${esc(t)}">sem saldo</span>`;
  }
  function decorar() {
    document.querySelectorAll('#m [data-add]').forEach((b) => {
      const code = String(b.dataset.add).split('|')[2];
      const h = badge(code, b.dataset.add);
      let el = b.previousElementSibling;
      if (!el || !el.classList.contains('capb')) { if (!h) return; b.insertAdjacentHTML('beforebegin', '<span class="capb"></span>'); el = b.previousElementSibling; }
      el.outerHTML = h || '<span class="capb" hidden></span>';
    });
    const order = lsGet('uacf.order', []);
    document.querySelectorAll('#ol [data-od]').forEach((b) => {
      const o = order[+b.dataset.od]; if (!o) return;
      const box = b.parentElement && b.parentElement.firstElementChild; if (!box) return;
      let el = box.querySelector('.capb');
      const h = badge(o.code, `${o.g}|${o.pos}|${o.code}`);
      if (!el) { if (!h) return; box.insertAdjacentHTML('beforeend', '<div></div>'); el = box.lastElementChild; el.outerHTML = h; }
      else el.outerHTML = h || '<span class="capb" hidden></span>';
    });
  }

  function painel() {
    let box = $('#capbox');
    if (!box) { const bd = $('#dr .bd'); if (!bd) return; bd.insertAdjacentHTML('afterbegin', '<div class="capbox" id="capbox"></div>'); box = $('#capbox'); }
    if (!logado) {
      box.innerHTML = `<b>Capivara Estoque</b><div class="sm mute" style="margin:4px 0 8px">${estado === 'erro' ? esc(msg) : 'Entre no Capivara para ver o saldo das peças e requisitar ao estoque.'}</div><a class="btn" href="${APP}">Entrar no Capivara</a>`;
      return;
    }
    const order = lsGet('uacf.order', []);
    const cad = order.filter((o) => prod(o.code)).length;
    box.innerHTML = `<b>Capivara Estoque</b>
      <label class="sm mute" for="capobra" style="display:block;margin-top:6px">Obra (saldo e requisição)</label>
      <select id="capobra">${obras.map((o) => `<option value="${esc(o.id)}"${o.id === obra ? ' selected' : ''}>${esc(o.nome)}</option>`).join('')}</select>
      <div class="sm mute" style="margin-bottom:8px">${estado === 'ok' ? (order.length ? `${cad} de ${order.length} peça(s) da lista cadastradas no estoque.` : 'Adicione peças com o botão +.') : estado === 'erro' ? esc(msg) : 'Carregando cadastro e saldos…'}
        ${estado !== 'carregando' ? ` <a href="#" id="capupd">Atualizar</a>` : ''}</div>
      ${podeCad && estado === 'ok' && cad < order.length ? `<button class="btn" id="capcadall" type="button" style="margin-bottom:8px">＋ Cadastrar ${order.length - cad} peça(s) sem cadastro</button>` : ''}
      <button class="btn cam" id="capreq" type="button"${order.length && estado === 'ok' ? '' : ' disabled'}>Requisitar no Capivara</button>
      <div class="sm mute" style="margin-top:6px">Abre a Solicitação do Capivara com estas peças; lá você informa a aplicação e a OS e envia para aprovação.</div>`;
  }
  function render() { painel(); decorar(); }

  function requisitar() {
    const order = lsGet('uacf.order', []);
    if (!order.length) return;
    const serie = String(lsGet('uacf.ser', '') || '').trim();
    const ped = {
      v: 1, em: Date.now(), origem: 'catalogo-uacf17', obra, serie,
      itens: order.map((o) => { const p = prod(o.code); return { grupo: o.g, pos: o.pos, fab: o.code, desc: o.d, qty: Math.max(1, Number(o.q) || 1), cap: p ? String(p.code) : null }; }),
    };
    try { localStorage.setItem(PEDIDO_KEY, JSON.stringify(ped)); } catch (e) { alert('Não foi possível guardar a lista neste navegador.'); return; }
    location.href = APP;
  }

  let _cat = null;
  async function pecaDoCatalogo(g, pos, code) {
    try { _cat = _cat || await fetch('catalog.json').then((r) => r.json()); } catch (e) { _cat = null; }
    const gr = _cat && _cat.groups.find((x) => x.c === g);
    return gr && gr.p.find((x) => x.pos === pos && x.code === code) || null;
  }
  async function cadastrar(ctxs) {
    const itens = [];
    for (const c of ctxs) {
      const [g, pos, code] = String(c).split('|');
      if (!code || prod(code)) continue;
      const p = await pecaDoCatalogo(g, pos, code);
      itens.push({ grupo: g, pos, fab: code, desc: p ? p.pt : code, desc2: p ? [p.note, p.en].filter(Boolean).join(' · ') : '' });
    }
    if (!itens.length) return;
    const ped = { v: 1, tipo: 'cadastro', em: Date.now(), origem: 'catalogo-uacf17', obra, itens, volta: location.hash.slice(1) };
    try { localStorage.setItem(PEDIDO_KEY, JSON.stringify(ped)); localStorage.setItem(RECARREGAR_KEY, '1'); } catch (e) { alert('Não foi possível guardar a lista neste navegador.'); return; }
    location.href = APP;
  }

  async function atualizar(forcar) {
    estado = 'carregando'; render();
    try {
      indexar(await lerDoc(forcar));
      const pref = lsGet(OBRA_KEY, '') || localStorage.getItem(OBRA_CAP_KEY) || '';
      obra = obras.some((o) => o.id === obra) ? obra : (obras.find((o) => o.id === pref) || obras[0] || {}).id || '';
      await carregarSaldos();
      estado = 'ok';
    } catch (e) {
      console.warn('Capivara:', e);
      estado = 'erro'; msg = 'Não foi possível ler o estoque (' + (e && e.message || e) + ').';
    }
    render();
  }

  function carregarScript(src) {
    return new Promise((ok, ko) => { const s = document.createElement('script'); s.src = src; s.onload = ok; s.onerror = () => ko(new Error('falha ao carregar ' + src)); document.head.appendChild(s); });
  }

  async function iniciar() {
    try {
      if (!window.supabase) await carregarScript(SUPABASE_JS);
      sb = window.supabase.createClient(SUPABASE_URL, SUPABASE_ANON_KEY);
      const { data } = await sb.auth.getSession();
      logado = !!(data && data.session);
    } catch (e) { estado = 'erro'; msg = 'Sem conexão com o Capivara.'; logado = false; }
    render();
    if (!logado) return;
    try {
      const { data: s } = await sb.auth.getSession();
      const { data: pf } = await sb.from('profiles').select('papel,setor,ativo').eq('id', s.session.user.id).maybeSingle();
      podeCad = !!(pf && pf.ativo && (pf.papel === 'admin' || pf.papel === 'encarregado' || pf.setor === 'almoxarifado'));
    } catch (e) { podeCad = false; }
    let forcar = false; try { forcar = localStorage.getItem(RECARREGAR_KEY) === '1'; localStorage.removeItem(RECARREGAR_KEY); } catch (e) {}
    atualizar(forcar);
  }

  document.addEventListener('change', (e) => {
    if (e.target && e.target.id === 'capobra') {
      obra = e.target.value; try { localStorage.setItem(OBRA_KEY, JSON.stringify(obra)); } catch (x) {}
      estado = 'carregando'; render();
      carregarSaldos().then(() => { estado = 'ok'; render(); }, (x) => { estado = 'erro'; msg = 'Erro ao ler saldos (' + x.message + ').'; render(); });
    }
  });
  document.addEventListener('click', (e) => {
    const cb = e.target && e.target.closest && e.target.closest('[data-capcad]');
    if (cb) { e.preventDefault(); e.stopPropagation(); cadastrar([cb.dataset.capcad]); return; }
    if (e.target && e.target.id === 'capcadall') { e.preventDefault(); cadastrar(lsGet('uacf.order', []).map((o) => `${o.g}|${o.pos}|${o.code}`)); }
  }, true);
  document.addEventListener('click', (e) => {
    const t = e.target;
    if (t && t.id === 'capreq') { e.preventDefault(); requisitar(); }
    if (t && t.id === 'capupd') { e.preventDefault(); atualizar(true); }
  });
  // o catálogo redesenha a tela e a lista a todo momento: reaplica as etiquetas (sem laço — só reage a nós novos)
  let agendado = false;
  const mo = new MutationObserver((muts) => {
    if (agendado) return;
    if (!muts.some((m) => [...m.addedNodes].some((n) => n.nodeType === 1 && !(n.classList && n.classList.contains('capb'))))) return;
    agendado = true; requestAnimationFrame(() => { agendado = false; mo.disconnect(); render(); observar(); });
  });
  function observar() { ['#m', '#ol'].forEach((s) => { const el = $(s); if (el) mo.observe(el, { childList: true, subtree: true }); }); }
  observar();
  iniciar();
})();
