/* Documento auxiliar (DANFE, DACTE, DANFSe) montado no navegador a partir do XML — trazido do Controle de Notas. */
(function(){
const escapeHtml=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const DA_CODE128 = ['212222', '222122', '222221', '121223', '121322', '131222', '122213', '122312', '132212', '221213',
  '221312', '231212', '112232', '122132', '122231', '113222', '123122', '123221', '223211', '221132',
  '221231', '213212', '223112', '312131', '311222', '321122', '321221', '312212', '322112', '322211',
  '212123', '212321', '232121', '111323', '131123', '131321', '112313', '132113', '132311', '211313',
  '231113', '231311', '112133', '112331', '132131', '113123', '113321', '133121', '313121', '211331',
  '231131', '213113', '213311', '213131', '311123', '311321', '331121', '312113', '312311', '332111',
  '314111', '221411', '431111', '111224', '111422', '121124', '121421', '141122', '141221', '112214',
  '112412', '122114', '122411', '142112', '142211', '241211', '221114', '413111', '241112', '134111',
  '111242', '121142', '121241', '114212', '124112', '124211', '411212', '421112', '421211', '212141',
  '214121', '412121', '111143', '111341', '131141', '114113', '114311', '411113', '411311', '113141',
  '114131', '311141', '411131', '211412', '211214', '211232', '2331112'];

// Código de barras CODE-128C (só dígitos, quantidade par) em SVG — o mesmo
// padrão usado no DANFE/DACTE para a chave de acesso.
function daCodigoBarrasSvg(digitos) {
  if (!digitos || digitos.length % 2) return '';
  const codigos = [105];
  for (let i = 0; i < digitos.length; i += 2) codigos.push(Number(digitos.slice(i, i + 2)));
  let soma = 105;
  for (let i = 1; i < codigos.length; i++) soma += codigos[i] * i;
  codigos.push(soma % 103, 106);
  let x = 10; let barras = '';
  for (const c of codigos) {
    const larguras = DA_CODE128[c];
    for (let i = 0; i < larguras.length; i++) {
      const w = Number(larguras[i]);
      if (i % 2 === 0) barras += `<rect x="${x}" y="0" width="${w}" height="50"/>`;
      x += w;
    }
  }
  return `<svg class="barras" viewBox="0 0 ${x + 10} 50" preserveAspectRatio="none" xmlns="http://www.w3.org/2000/svg">${barras}</svg>`;
}

const daEsc = (s) => escapeHtml(s ?? '');
function daEl(pai, nome) { return pai ? pai.getElementsByTagNameNS('*', nome)[0] || null : null; }
function daTodos(pai, nome) { return pai ? Array.from(pai.getElementsByTagNameNS('*', nome)) : []; }
function daTxt(pai, nome) { const e = daEl(pai, nome); return e ? e.textContent.trim() : ''; }
// Filho direto (para não pegar, por exemplo, o xNome do endereço de outro grupo).
function daFilho(pai, nome) {
  if (!pai) return null;
  for (const c of pai.children) if (c.localName === nome) return c;
  return null;
}
function daNum(v, casas = 2) {
  if (v === '' || v == null) return '';
  const n = Number(v);
  if (!Number.isFinite(n)) return String(v);
  return n.toLocaleString('pt-BR', { minimumFractionDigits: casas, maximumFractionDigits: casas });
}
function daQtd(v) {
  if (v === '' || v == null) return '';
  const n = Number(v);
  if (!Number.isFinite(n)) return String(v);
  return n.toLocaleString('pt-BR', { minimumFractionDigits: Number.isInteger(n) ? 0 : 2, maximumFractionDigits: 4 });
}
function daDoc(v) {
  const d = String(v || '').replace(/\D/g, '');
  if (d.length === 14) return d.replace(/^(\d{2})(\d{3})(\d{3})(\d{4})(\d{2})$/, '$1.$2.$3/$4-$5');
  if (d.length === 11) return d.replace(/^(\d{3})(\d{3})(\d{3})(\d{2})$/, '$1.$2.$3-$4');
  return v || '';
}
function daCep(v) { const d = String(v || '').replace(/\D/g, ''); return d.length === 8 ? d.replace(/^(\d{5})(\d{3})$/, '$1-$2') : (v || ''); }
function daFone(v) {
  const d = String(v || '').replace(/\D/g, '');
  if (d.length === 10) return d.replace(/^(\d{2})(\d{4})(\d{4})$/, '($1) $2-$3');
  if (d.length === 11) return d.replace(/^(\d{2})(\d{5})(\d{4})$/, '($1) $2-$3');
  return v || '';
}
function daChave(v) { return String(v || '').replace(/\D/g, '').replace(/(\d{4})(?=\d)/g, '$1 '); }
function daData(v) {
  const m = String(v || '').match(/^(\d{4})-(\d{2})-(\d{2})/);
  return m ? `${m[3]}/${m[2]}/${m[1]}` : (v || '');
}
function daHora(v) { const m = String(v || '').match(/T(\d{2}:\d{2}:\d{2})/); return m ? m[1] : ''; }
function daDataHora(v) { return v ? `${daData(v)} ${daHora(v)}`.trim() : ''; }
function daDocDe(grupo) { return daDoc(daTxt(grupo, 'CNPJ') || daTxt(grupo, 'CPF')); }
function daEndereco(ender) {
  if (!ender) return '';
  const partes = [daTxt(ender, 'xLgr'), daTxt(ender, 'nro'), daTxt(ender, 'xCpl')].filter(Boolean);
  return partes.join(', ');
}

// Campo com rótulo pequeno e valor (o "quadrinho" padrão do DANFE).
function daC(rotulo, valor, opts = {}) {
  const estilo = [opts.flex != null ? `flex:${opts.flex}` : '', opts.w ? `flex:0 0 ${opts.w}` : ''].filter(Boolean).join(';');
  const cls = ['c', opts.dir ? 'dir' : '', opts.centro ? 'centro' : '', opts.destaque ? 'destaque' : ''].filter(Boolean).join(' ');
  return `<div class="${cls}" style="${estilo}"><span class="r">${daEsc(rotulo)}</span><span class="v">${valor === undefined || valor === null || valor === '' ? '&nbsp;' : daEsc(valor)}</span></div>`;
}
const daLinha = (...campos) => `<div class="l">${campos.join('')}</div>`;
const daSecao = (titulo) => `<div class="sec">${daEsc(titulo)}</div>`;

const DA_CSS = `
  *{box-sizing:border-box}
  body{margin:0;background:#e9ebef;font-family:Arial,Helvetica,sans-serif;color:#000}
  .barra-topo{position:sticky;top:0;z-index:5;display:flex;gap:8px;align-items:center;padding:10px 16px;background:#1f2430;color:#fff;font-size:13px}
  .barra-topo button,.barra-topo a{background:#f5a524;color:#1f2430;border:0;border-radius:6px;padding:7px 14px;font-weight:700;font-size:13px;cursor:pointer;text-decoration:none}
  .barra-topo a.sec2{background:#3a4152;color:#fff}
  .barra-topo .info{opacity:.75;margin-left:auto;font-size:12px}
  .folha{position:relative;width:210mm;min-height:297mm;margin:16px auto;background:#fff;padding:7mm;box-shadow:0 2px 12px rgba(0,0,0,.25);font-size:8.5px;overflow:hidden}
  .l{display:flex;width:100%}
  .c{flex:1;border:1px solid #000;margin:0 -1px -1px 0;padding:1px 3px 2px;min-height:22px;min-width:0;overflow:hidden}
  .c .r{display:block;font-size:6.2px;text-transform:uppercase;line-height:1.25;color:#222}
  .c .v{display:block;font-size:9px;font-weight:600;line-height:1.3;white-space:pre-wrap;word-break:break-word}
  .c.dir .v{text-align:right}.c.centro .v{text-align:center}
  .c.destaque .v{font-size:11px;font-weight:700}
  .sec{font-size:7.5px;font-weight:700;text-transform:uppercase;margin:5px 0 1px}
  .canhoto{display:flex;border:1px dashed #000;margin-bottom:6px}
  .cab{display:flex;align-items:stretch}
  .cab .emit{flex:0 0 40%;border:1px solid #000;margin:0 -1px -1px 0;padding:4px 6px;text-align:center}
  .cab .emit .nome{font-size:12px;font-weight:700;margin:2px 0 4px}
  .cab .emit .end{font-size:8.5px;line-height:1.4}
  .cab .titulo{flex:0 0 17%;border:1px solid #000;margin:0 -1px -1px 0;padding:4px;text-align:center}
  .cab .titulo .t1{font-size:15px;font-weight:700}
  .cab .titulo .t2{font-size:7.5px;margin:2px 0 4px}
  .cab .titulo .es{display:flex;justify-content:center;align-items:center;gap:6px;font-size:8px;text-align:left}
  .cab .titulo .es b{border:1px solid #000;padding:2px 6px;font-size:13px}
  .cab .titulo .num{font-size:10px;font-weight:700;margin-top:4px;line-height:1.4}
  .cab .chave{flex:1;display:flex;flex-direction:column}
  .cab .chave .bc{border:1px solid #000;margin:0 -1px -1px 0;padding:4px 6px}
  .barras{display:block;width:100%;height:42px}
  .cab .chave .consulta{flex:1;border:1px solid #000;margin:0 -1px -1px 0;padding:4px 6px;font-size:8.5px;text-align:center;display:flex;align-items:center;justify-content:center}
  table.itens{width:100%;border-collapse:collapse;font-size:7.4px}
  table.itens th{border:1px solid #000;font-size:6.2px;font-weight:700;padding:2px;text-transform:uppercase;background:#f2f2f2}
  table.itens td{border-left:1px solid #000;border-right:1px solid #000;padding:2px 3px;vertical-align:top}
  table.itens tbody tr:last-child td{border-bottom:1px solid #000}
  table.itens td.n{text-align:right;white-space:nowrap}
  table.itens td.cen{text-align:center}
  table.itens .info-item{font-size:6.8px;color:#333;font-style:italic}
  table.itens .info-item.ibs{font-style:normal;color:#0b4a8b}
  .obs{border:1px solid #000;padding:3px 5px;min-height:60px;font-size:8px;white-space:pre-wrap;word-break:break-word}
  .obs .r{display:block;font-size:6.2px;text-transform:uppercase;margin-bottom:2px}
  .dup{display:flex;flex-wrap:wrap;border:1px solid #000;padding:2px}
  .dup div{flex:0 0 25%;font-size:8px;padding:2px 4px}
  .marca{position:absolute;top:42%;left:50%;transform:translate(-50%,-50%) rotate(-30deg);font-size:46px;font-weight:700;color:rgba(200,0,0,.18);white-space:nowrap;pointer-events:none}
  .rodape{margin-top:6px;font-size:7px;color:#555;text-align:right}
  @media print{
    @page{size:A4;margin:0}
    body{background:#fff}
    .barra-topo{display:none}
    .folha{margin:0;box-shadow:none;width:auto;min-height:auto}
    table.itens thead{display:table-header-group}
    table.itens tr{page-break-inside:avoid}
  }`;

function daPagina(titulo, corpo, { urlXml, nomeArquivo, css = '', scripts = '' } = {}) {
  return `<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>${daEsc(titulo)}</title><style>${DA_CSS}${css}</style></head><body>
<div class="barra-topo">
  <button type="button" onclick="window.print()">🖨️ Imprimir / Salvar PDF</button>
  ${urlXml ? `<a class="sec2" href="${daEsc(urlXml)}" target="_blank" rel="noopener">Ver XML original</a>` : ''}
  <span class="info">${daEsc(nomeArquivo || '')} · Representação gerada a partir do XML anexado</span>
</div>
${corpo}
${scripts}
</body></html>`;
}

// Marca d'água quando o documento não tem autorização válida.
function daMarca(tpAmb, cStat, temProtocolo) {
  if (tpAmb === '2') return '<div class="marca">HOMOLOGAÇÃO — SEM VALOR FISCAL</div>';
  if (!temProtocolo) return '<div class="marca">SEM PROTOCOLO DE AUTORIZAÇÃO</div>';
  if (cStat && !['100', '150'].includes(cStat)) return '<div class="marca">NÃO AUTORIZADA</div>';
  return '';
}

const DA_MOD_FRETE = {
  0: '0 - Por conta do Remetente', 1: '1 - Por conta do Destinatário', 2: '2 - Por conta de Terceiros',
  3: '3 - Próprio por conta do Remetente', 4: '4 - Próprio por conta do Destinatário', 9: '9 - Sem Ocorrência de Transporte',
};

// Reforma tributária (NT 2025.002): grupo IBSCBS do item/do CT-e. Devolve
// os valores já lidos, ou null quando o XML não tem o grupo.
function daLerIbsCbs(grupo) {
  if (!grupo) return null;
  const g = daEl(grupo, 'gIBSCBS');
  const uf = daEl(g, 'gIBSUF'); const mun = daEl(g, 'gIBSMun'); const cbs = daEl(g, 'gCBS');
  return {
    cst: daTxt(grupo, 'CST'), cClassTrib: daTxt(grupo, 'cClassTrib'), vBC: daTxt(g, 'vBC'),
    pIBSUF: daTxt(uf, 'pIBSUF'), vIBSUF: daTxt(uf, 'vIBSUF'), pIBSMun: daTxt(mun, 'pIBSMun'), vIBSMun: daTxt(mun, 'vIBSMun'),
    vIBS: daTxt(g, 'vIBS'), pCBS: daTxt(cbs, 'pCBS'), vCBS: daTxt(cbs, 'vCBS'),
  };
}
function daIbsCbsLinhaItem(t) {
  if (!t) return '';
  const partes = [`CST ${t.cst}`, t.cClassTrib && `cClassTrib ${t.cClassTrib}`, t.vBC && `BC R$ ${daNum(t.vBC)}`,
    `IBS UF ${daNum(t.pIBSUF, 2)}% R$ ${daNum(t.vIBSUF)}`, `IBS Mun ${daNum(t.pIBSMun, 2)}% R$ ${daNum(t.vIBSMun)}`,
    `CBS ${daNum(t.pCBS, 2)}% R$ ${daNum(t.vCBS)}`].filter(Boolean);
  return `<div class="info-item ibs">IBS/CBS: ${daEsc(partes.join(' · '))}</div>`;
}

// ---------------------------------------------------------------------------
// Leiaute "caixas" (DANFE e DACTE no modelo com IBS/CBS): cada campo é uma
// caixa com rótulo miúdo em cima e o valor em fonte monoespaçada.
// ---------------------------------------------------------------------------
const DA_CSS_CAIXAS = `
  .cx{font-family:'Courier New',Courier,monospace;padding:6mm 7mm}
  .cx .l{display:flex;width:100%}
  .cx .c{flex:1;border:1px solid #000;margin:0 -1px -1px 0;padding:1px 3px 2px;min-height:21px;min-width:0;overflow:hidden}
  .cx .c .r{display:block;font-family:'Courier New',monospace;font-size:5.8px;text-transform:uppercase;line-height:1.3;color:#000;letter-spacing:-.1px}
  .cx .c .v{display:block;font-family:'Courier New',monospace;font-size:10px;font-weight:400;line-height:1.25;white-space:pre-wrap;word-break:break-word}
  .cx .c.dir .v{text-align:right}.cx .c.centro .v{text-align:center}
  .cx .c.destaque .v{font-size:10.5px;font-weight:700}
  .cx .sec{font-family:'Courier New',monospace;font-size:6.5px;font-weight:700;text-transform:uppercase;margin:6px 0 1px}
  .cx .sem-borda{border:0}
  .cx .tit-sec{text-align:center;font-size:7px;text-transform:uppercase;border:1px solid #000;margin:0 -1px -1px 0;padding:1px}
  .cx .corte{border-top:1px dashed #000;margin:6px 0 10px}
  .cx .barras{height:34px}
  .cx table.it{width:100%;border-collapse:collapse;font-family:'Courier New',monospace;font-size:7px}
  .cx table.it th{border:1px solid #000;font-size:6px;font-weight:700;padding:3px 2px;text-transform:uppercase}
  .cx table.it td{border-left:1px solid #000;border-right:1px solid #000;padding:2px 3px;vertical-align:top}
  .cx table.it tbody tr{border-bottom:1px solid #000}
  .cx table.it td.desc{font-size:9.5px;line-height:1.3}
  .cx table.it td.desc .ncm{display:block;font-size:6px;text-align:right;margin-top:6px}
  .cx table.it td.n{text-align:right;white-space:nowrap}
  .cx table.it td.mini{font-size:6.4px;white-space:pre;line-height:1.35}
  .cx .qrbox{display:flex;align-items:center;justify-content:center}
  .cx .qrbox svg{width:78px;height:78px}`;

function daCx(rotulo, valor, opts = {}) {
  const estilo = opts.flex != null ? `flex:${opts.flex}` : '';
  const cls = ['c', opts.dir ? 'dir' : '', opts.centro ? 'centro' : '', opts.destaque ? 'destaque' : ''].filter(Boolean).join(' ');
  const v = valor === undefined || valor === null || valor === '' ? '&nbsp;' : (opts.html ? valor : daEsc(valor));
  return `<div class="${cls}" style="${estilo}${opts.estilo ? `;${opts.estilo}` : ''}"><span class="r">${daEsc(rotulo)}</span><span class="v">${v}</span></div>`;
}
const daL = (...c) => `<div class="l">${c.join('')}</div>`;
const daSec = (t) => `<div class="sec">${daEsc(t)}</div>`;
// "IBS UF........0,45": rótulo e valor alinhados com pontos, como no DANFE.
const daPontos = (rot, val, largura) => `${rot}${'.'.repeat(Math.max(1, largura - rot.length - String(val).length))}${val}`;
function daQrScript(alvoId, texto) {
  if (!texto) return '';
  return `<script src="https://cdn.jsdelivr.net/npm/qrcode-generator@1.4.4/qrcode.js"><\/script>
<script>try{var q=qrcode(0,'M');q.addData(${JSON.stringify(texto)});q.make();document.getElementById(${JSON.stringify(alvoId)}).innerHTML=q.createSvgTag({cellSize:2,margin:0,scalable:true});}catch(e){}<\/script>`;
}

const DA_CRT = { 1: '1 - Simples Nacional', 2: '2 - Simples Nacional - excesso de sublimite', 3: '3 - Regime Normal', 4: '4 - Simples Nacional - MEI' };

function daMontarDanfe(doc, extra) {
  const inf = daEl(doc, 'infNFe');
  const ide = daFilho(inf, 'ide');
  const emit = daFilho(inf, 'emit'); const enderEmit = daFilho(emit, 'enderEmit');
  const dest = daFilho(inf, 'dest'); const enderDest = daFilho(dest, 'enderDest');
  const totalGrupo = daFilho(inf, 'total');
  const tot = daFilho(totalGrupo, 'ICMSTot');
  const ibsTot = daFilho(totalGrupo, 'IBSCBSTot'); const isTot = daFilho(totalGrupo, 'ISTot');
  const issTot = daFilho(totalGrupo, 'ISSQNtot'); const mono = daEl(ibsTot, 'gMono');
  const transp = daFilho(inf, 'transp'); const transporta = daFilho(transp, 'transporta');
  const vol = daFilho(transp, 'vol'); const veic = daFilho(transp, 'veicTransp');
  const cobr = daFilho(inf, 'cobr'); const fat = daFilho(cobr, 'fat');
  const infAdic = daFilho(inf, 'infAdic');
  const prot = daEl(doc, 'infProt');
  const chave = (inf.getAttribute('Id') || '').replace(/\D/g, '') || daTxt(prot, 'chNFe');
  const nNF = Number(daTxt(ide, 'nNF')) || daTxt(ide, 'nNF');
  const serie = daTxt(ide, 'serie');
  const protocolo = prot ? `${daTxt(prot, 'nProt')} ${daDataHora(daTxt(prot, 'dhRecbto'))}` : '';
  const qrNfe = daTxt(daEl(doc, 'infNFeSupl'), 'qrCode');

  const canhoto = `
  ${daL(daCx('', `RECEBEMOS DE ${daTxt(emit, 'xNome')} OS PRODUTOS CONSTANTES NA NOTA FISCAL INDICADA AO LADO.`, { flex: 8, estilo: 'font-size:8px' }),
    `<div class="c centro" style="flex:1.2;border-bottom:0"><span class="r" style="text-align:center">NF-e</span><span class="v" style="font-weight:700">Nº ${daEsc(nNF)}</span></div>`)}
  ${daL(daCx('Data de recebimento', '', { flex: 2 }), daCx('Identificação e assinatura do recebedor', '', { flex: 6 }),
    `<div class="c centro" style="flex:1.2;border-top:0"><span class="v" style="font-size:9px">SÉRIE: ${daEsc(serie)}</span></div>`)}
  <div class="corte"></div>`;

  const fone = daFone(daTxt(enderEmit, 'fone'));
  const cabecalho = `
  <div class="l">
    <div class="c" style="flex:4.4;padding:10px 8px;font-size:10.5px;line-height:1.7">
      <div style="text-align:center;font-weight:700;margin-bottom:10px">${daEsc(daTxt(emit, 'xNome'))}</div>
      <div style="padding-left:40px">${daEsc(daEndereco(enderEmit))} - ${daEsc(daTxt(enderEmit, 'xBairro'))}<br>${daEsc(daTxt(enderEmit, 'xMun'))} - ${daEsc(daTxt(enderEmit, 'UF'))}<br>CEP: ${daEsc(daCep(daTxt(enderEmit, 'CEP')))}${fone ? `&nbsp;&nbsp;&nbsp; FONE: ${daEsc(fone)}` : ''}</div>
    </div>
    <div class="c" style="flex:1.2;text-align:center;font-size:7px;padding:8px 3px">
      DOCUMENTO AUXILIAR<br>DA NOTA FISCAL<br>ELETRÔNICA
      <div style="display:flex;justify-content:space-between;align-items:center;margin:8px 4px 4px;text-align:left;font-size:6px">
        <span>0 - ENTRADA<br>1 - SAÍDA</span><span style="border:1px solid #000;padding:1px 5px;font-size:9px">${daEsc(daTxt(ide, 'tpNF'))}</span>
      </div>
      <div style="font-size:10px;font-weight:700">Nº ${daEsc(nNF)}</div>
      <div style="margin-top:4px">SÉRIE: ${daEsc(serie)}</div>
    </div>
    <div style="flex:3.5;display:flex;flex-direction:column">
      ${daL(daCx('Controle do fisco', daCodigoBarrasSvg(chave), { html: true }))}
      ${daL(daCx('Chave de acesso', `<b style="font-size:8.3px;white-space:nowrap">${daEsc(daChave(chave))}</b>`, { centro: true, html: true }))}
      <div class="c" style="flex:1;text-align:center;font-size:8px;display:flex;align-items:center;justify-content:center">Consulta de autenticidade no portal nacional da NF-e<br>www.nfe.fazenda.gov.br/portal ou no site da Sefaz</div>
    </div>
  </div>
  ${daL(daCx('Natureza da operação', daTxt(ide, 'natOp'), { flex: 6 }), daCx('Protocolo de autorização de uso', protocolo, { flex: 3.9 }))}
  ${daL(daCx('Inscrição estadual', daTxt(emit, 'IE'), { flex: 3 }), daCx('I.E. do subs. tributário', daTxt(emit, 'IEST'), { flex: 3 }), daCx('CNPJ', daDocDe(emit), { flex: 3.9, estilo: 'padding-left:50px' }))}
  ${daL(daCx('Código do regime tributário', DA_CRT[daTxt(emit, 'CRT')] || daTxt(emit, 'CRT'), { flex: 6 }), daCx('Tipo de regime de apuração do IBS e da CBS', daTxt(emit, 'tpRegIBSCBS') || daTxt(ide, 'tpRegIBSCBS'), { flex: 3.9 }))}`;

  const destinatario = dest ? `
  ${daSec('Destinatário / Remetente')}
  ${daL(daCx('Razão social', daTxt(dest, 'xNome'), { flex: 6 }), daCx('CNPJ', daDocDe(dest) || daTxt(dest, 'idEstrangeiro'), { flex: 2.6 }), daCx('Data emissão', daData(daTxt(ide, 'dhEmi') || daTxt(ide, 'dEmi')), { flex: 1.2 }))}
  ${daL(daCx('Endereço', daEndereco(enderDest), { flex: 4.8 }), daCx('Bairro / Distrito', daTxt(enderDest, 'xBairro'), { flex: 2 }), daCx('CEP', daCep(daTxt(enderDest, 'CEP')), { flex: 1.8, estilo: 'padding-left:30px' }), daCx('Data entrada / saída', daData(daTxt(ide, 'dhSaiEnt') || daTxt(ide, 'dSaiEnt')), { flex: 1.2 }))}
  ${daL(daCx('Município', daTxt(enderDest, 'xMun'), { flex: 3.6 }), daCx('Fone / Fax', daTxt(enderDest, 'fone') ? `FONE: ${daFone(daTxt(enderDest, 'fone'))}` : '', { flex: 2.2 }), daCx('UF', daTxt(enderDest, 'UF'), { flex: 0.5 }), daCx('Inscrição estadual', daTxt(dest, 'IE'), { flex: 2.3 }), daCx('Hora entrada / saída', daHora(daTxt(ide, 'dhSaiEnt')) || daTxt(ide, 'hSaiEnt'), { flex: 1.2 }))}` : '';

  const dups = daTodos(cobr, 'dup');
  const fatura = `
  ${daSec('Fatura / Duplicata')}
  <div class="c" style="min-height:34px;font-size:8px;padding:3px">${daEsc(dups.map((d) => `${daTxt(d, 'nDup')} Ve.${daData(daTxt(d, 'dVenc'))} R$${daNum(daTxt(d, 'vDup'))}`).join('    ') || (fat ? `Fatura ${daTxt(fat, 'nFat')} - V. Liq. R$${daNum(daTxt(fat, 'vLiq'))}` : ''))}</div>`;

  const n = (v) => daNum(v || '0');
  const totais = `
  ${daSec('Total dos produtos e total da nota')}
  ${daL(daCx('Valor total dos produtos', n(daTxt(tot, 'vProd')), { dir: true }), daCx('Valor do frete', n(daTxt(tot, 'vFrete')), { dir: true }), daCx('Valor do seguro', n(daTxt(tot, 'vSeg')), { dir: true }), daCx('Desconto', n(daTxt(tot, 'vDesc')), { dir: true }), daCx('Outras despesas acessórias', n(daTxt(tot, 'vOutro')), { dir: true }))}
  ${daL(daCx('Valor total da nota', n(daTxt(totalGrupo, 'vNFTot') || daTxt(tot, 'vNF')), { dir: true }))}
  ${daSec('Total do ICMS/IPI')}
  ${daL(daCx('Base de cálculo do ICMS', n(daTxt(tot, 'vBC')), { dir: true }), daCx('Valor do ICMS', n(daTxt(tot, 'vICMS')), { dir: true }), daCx('Base de cálculo do ICMS ST', n(daTxt(tot, 'vBCST')), { dir: true }), daCx('Valor do ICMS ST', n(daTxt(tot, 'vST')), { dir: true }), daCx('Valor do IPI', n(daTxt(tot, 'vIPI')), { dir: true }))}
  ${daL(daCx('Valor do FCP', n(daTxt(tot, 'vFCP')), { dir: true }), daCx('Valor do FCP retido por ST', n(daTxt(tot, 'vFCPST')), { dir: true }), daCx('Valor do DIFAL na UF de destino', n(daTxt(tot, 'vICMSUFDest')), { dir: true }), daCx('Valor do FCP na UF de destino', n(daTxt(tot, 'vFCPUFDest')), { dir: true }))}
  ${daL(daCx('BC do ICMS monofásico', n(daTxt(tot, 'qBCMono')), { dir: true }), daCx('Valor do ICMS monofásico', n(daTxt(tot, 'vICMSMono')), { dir: true }), daCx('BC do ICMS monofásico por retenção', n(daTxt(tot, 'qBCMonoReten')), { dir: true }), daCx('Valor do ICMS monofásico por retenção', n(daTxt(tot, 'vICMSMonoReten')), { dir: true }))}
  ${daSec('Total do IBS/CBS/IS')}
  ${daL(daCx('Valor da CBS', n(daTxt(daEl(ibsTot, 'gCBS'), 'vCBS')), { dir: true }), daCx('Valor do IBS UF', n(daTxt(daEl(ibsTot, 'gIBSUF'), 'vIBSUF')), { dir: true }), daCx('Valor do IBS município', n(daTxt(daEl(ibsTot, 'gIBSMun'), 'vIBSMun')), { dir: true }), daCx('Valor do imposto seletivo', n(daTxt(isTot, 'vIS')), { dir: true }))}
  ${daL(daCx('Valor do IBS monofásico', n(daTxt(mono, 'vIBSMono')), { dir: true }), daCx('Valor da CBS monofásica', n(daTxt(mono, 'vCBSMono')), { dir: true }), daCx('Valor do IBS monofásico por retenção', n(daTxt(mono, 'vIBSMonoReten')), { dir: true }), daCx('Valor da CBS monofásica por retenção', n(daTxt(mono, 'vCBSMonoReten')), { dir: true }))}
  ${daSec('Cálculo do ISSQN')}
  ${daL(daCx('Inscrição municipal', daTxt(emit, 'IM'), { flex: 1.3 }), daCx('Valor total dos serviços', n(daTxt(issTot, 'vServ')), { dir: true }), daCx('Base de cálculo do ISSQN', n(daTxt(issTot, 'vBC')), { dir: true }), daCx('Valor do ISSQN', n(daTxt(issTot, 'vISS')), { dir: true }))}`;

  const modFrete = { 0: '0-REMETENTE', 1: '1-DESTINATÁRIO', 2: '2-TERCEIROS', 3: '3-PRÓPRIO REMET.', 4: '4-PRÓPRIO DEST.', 9: '9-SEM FRETE' };
  const transporte = `
  ${daSec('Transportador / Volumes transportados')}
  ${daL(daCx('Nome / Razão social', daTxt(transporta, 'xNome'), { flex: 4 }), daCx('Frete por conta', modFrete[daTxt(transp, 'modFrete')] || daTxt(transp, 'modFrete'), { flex: 1.3 }), daCx('Código ANTT', daTxt(veic, 'RNTC'), { flex: 1.8 }), daCx('Placa do veículo', daTxt(veic, 'placa'), { flex: 0.9 }), daCx('UF', daTxt(veic, 'UF'), { flex: 0.4 }), daCx('CNPJ / CPF', daDocDe(transporta), { flex: 1.6 }))}
  ${daL(daCx('Endereço', daTxt(transporta, 'xEnder'), { flex: 4 }), daCx('Município', daTxt(transporta, 'xMun'), { flex: 4 }), daCx('UF', daTxt(transporta, 'UF'), { flex: 0.4 }), daCx('Inscrição estadual', daTxt(transporta, 'IE'), { flex: 1.6 }))}
  ${daL(daCx('Quantidade', daTxt(vol, 'qVol') || '0', { flex: 1.3 }), daCx('Espécie', daTxt(vol, 'esp'), { flex: 1.3 }), daCx('Marca', daTxt(vol, 'marca'), { flex: 1.4 }), daCx('Numeração', daTxt(vol, 'nVol') || '0,000', { flex: 3.1 }), daCx('Peso bruto', daNum(daTxt(vol, 'pesoB') || '0'), { flex: 1.4, dir: true }), daCx('Peso líquido', daNum(daTxt(vol, 'pesoL') || '0'), { flex: 1.4, dir: true }))}`;

  const linhasItens = daTodos(inf, 'det').map((det) => {
    const prod = daFilho(det, 'prod');
    const imp = daFilho(det, 'imposto');
    const icmsGrupo = daFilho(imp, 'ICMS'); const icms = icmsGrupo ? icmsGrupo.firstElementChild : null;
    const ipi = daEl(imp, 'IPITrib');
    const t = daLerIbsCbs(daFilho(imp, 'IBSCBS'));
    const cst = icms ? `${daTxt(icms, 'orig')}${daTxt(icms, 'CST') || daTxt(icms, 'CSOSN')}` : '';
    const v = (x) => daNum(x || '0');
    const p = (x) => `${daNum(x || '0')}%`;
    const bases = [daPontos('IBS/CBS', v(t && t.vBC), 17), daPontos('IPI', v(daTxt(ipi, 'vBC')), 17)].join('\n');
    const aliq = [`${daPontos('IBS UF', p(t && t.pIBSUF), 13)}  / ${daPontos('CBS', p(t && t.pCBS), 10)}`, `${daPontos('IBS MUN', p(t && t.pIBSMun), 13)}  / ${daPontos('IPI', p(daTxt(ipi, 'pIPI')), 10)}`].join('\n');
    const valores = [`${daPontos('IBS UF', v(t && t.vIBSUF), 15)}  / ${daPontos('CBS', v(t && t.vCBS), 12)}`, `${daPontos('IBS MUN', v(t && t.vIBSMun), 15)}  / ${daPontos('IPI', v(daTxt(ipi, 'vIPI')), 12)}`].join('\n');
    const infItem = daTxt(det, 'infAdProd');
    const tags = [`[NCM ${daTxt(prod, 'NCM')}]`, t && t.cClassTrib ? `[cClassTrib ${t.cClassTrib}]` : ''].filter(Boolean).join(' ');
    return `<tr>
      <td class="desc">(${daEsc(daTxt(prod, 'cProd'))})<br>${daEsc(daTxt(prod, 'xProd'))}${infItem ? `<br>${daEsc(infItem)}` : ''}<span class="ncm">${daEsc(tags)}</span></td>
      <td class="mini">${daEsc(`${daPontos('CST', cst, 9)}\n${daPontos('CFOP', daTxt(prod, 'CFOP'), 9)}`)}</td>
      <td class="n">${daEsc(daNum(daTxt(prod, 'qCom'), 4))}<br>[${daEsc(daTxt(prod, 'uCom'))}]</td>
      <td class="n">${daEsc(daNum(daTxt(prod, 'vUnCom'), 4))}</td>
      <td class="n">${daEsc(daNum(daTxt(prod, 'vProd')))}</td>
      <td class="mini">${daEsc(bases)}</td>
      <td class="mini">${daEsc(aliq)}</td>
      <td class="mini">${daEsc(valores)}</td>
    </tr>`;
  }).join('');
  const itens = `
  ${daSec('Dados dos produtos / serviços')}
  <table class="it"><thead><tr>
    <th style="width:23%">Descrição do produto / serviço</th><th style="width:7%">CST / CFOP</th><th style="width:8%">Qtd / Un</th><th style="width:8%">Vlr unit</th><th style="width:8%">Vlr total</th><th style="width:10%">Bases de cálculo</th><th style="width:15%">Alíquotas</th><th>Valor dos tributos</th>
  </tr></thead><tbody>${linhasItens}</tbody></table>`;

  const infCpl = daTxt(infAdic, 'infCpl');
  const textoFatura = fat ? `Fatura: ${daTxt(fat, 'nFat')}/V. Orig. R$${daNum(daTxt(fat, 'vOrig'))}/V. Desc. R$${daNum(daTxt(fat, 'vDesc') || '0')}/V. Liq. R$${daNum(daTxt(fat, 'vLiq'))}.` : '';
  const adicionais = `
  <div style="display:flex;justify-content:space-between;margin-top:18px">${daSec('Dados adicionais')}<div class="sec" style="width:20%;text-align:center">QR Code</div></div>
  <div class="l" style="gap:6px">
    <div class="l" style="flex:4">
      <div class="c" style="flex:1.75;min-height:90px"><span class="r" style="font-weight:700">Informações complementares</span><span class="v" style="font-size:8px">${daEsc([infCpl, textoFatura].filter(Boolean).join('\n'))}</span></div>
      <div class="c" style="flex:1.5"><span class="r">Reservado ao fisco</span><span class="v" style="font-size:8px">${daEsc(daTxt(infAdic, 'infAdFisco'))}</span></div>
    </div>
    <div class="c qrbox" style="flex:1" id="qrNfe"></div>
  </div>`;

  const corpo = `<div class="folha cx">${daMarca(daTxt(ide, 'tpAmb'), daTxt(prot, 'cStat'), !!prot)}
    ${canhoto}${cabecalho}${destinatario}${fatura}${totais}${transporte}${itens}${adicionais}
    <div class="rodape">Gerado pelo Capivara Estoque a partir do XML · ${daEsc(prot ? `${daTxt(prot, 'cStat')} - ${daTxt(prot, 'xMotivo')}` : 'XML sem protocolo')}</div>
  </div>`;
  return daPagina(`DANFE NF ${daTxt(ide, 'nNF')} - ${daTxt(emit, 'xNome')}`, corpo, { ...extra, css: DA_CSS_CAIXAS, scripts: daQrScript('qrNfe', qrNfe) });
}

// Resumo da NF-e (resNFe), que é o que o Ambiente Nacional entrega antes da
// manifestação do destinatário: não tem itens, só os dados principais.
function daMontarResumoNfe(doc, extra) {
  const r = daEl(doc, 'resNFe');
  const sit = { 1: 'Autorizada', 2: 'Denegada', 3: 'Cancelada' }[daTxt(r, 'cSitNFe')] || daTxt(r, 'cSitNFe');
  const chave = daTxt(r, 'chNFe');
  const corpo = `<div class="folha cx" style="min-height:auto">
    <div class="l">
      <div class="c" style="flex:1.2;text-align:center;padding:8px"><b style="font-size:12px">RESUMO NF-e</b><br><span style="font-size:7px">O XML completo (com os itens) chega após a manifestação do destinatário.</span></div>
      <div style="flex:3;display:flex;flex-direction:column">${daL(daCx('Controle do fisco', daCodigoBarrasSvg(chave), { html: true }))}${daL(daCx('Chave de acesso', daChave(chave), { centro: true }))}</div>
    </div>
    ${daL(daCx('Emitente', daTxt(r, 'xNome'), { flex: 5 }), daCx('CNPJ / CPF', daDoc(daTxt(r, 'CNPJ') || daTxt(r, 'CPF')), { flex: 2 }), daCx('Inscrição estadual', daTxt(r, 'IE'), { flex: 2 }))}
    ${daL(daCx('Data de emissão', daDataHora(daTxt(r, 'dhEmi'))), daCx('Tipo', daTxt(r, 'tpNF') === '0' ? '0 - Entrada' : '1 - Saída'), daCx('Valor total da nota', daNum(daTxt(r, 'vNF')), { dir: true, destaque: true }), daCx('Protocolo', daTxt(r, 'nProt')), daCx('Situação', sit))}
  </div>`;
  return daPagina(`Resumo NF-e - ${daTxt(r, 'xNome')}`, corpo, { ...extra, css: DA_CSS_CAIXAS });
}

const DA_MODAL_CTE = { '01': 'RODOVIÁRIO', '02': 'AÉREO', '03': 'AQUAVIÁRIO', '04': 'FERROVIÁRIO', '05': 'DUTOVIÁRIO', '06': 'MULTIMODAL' };
const DA_TP_CTE = { 0: 'CT-e Normal', 1: 'CT-e Complementar', 2: 'CT-e de Anulação', 3: 'CT-e Substituto' };
const DA_TP_SERV_CTE = { 0: 'Normal', 1: 'Subcontratação', 2: 'Redespacho', 3: 'Redespacho Intermediário', 4: 'Serviço Vinculado a Multimodal' };

// Bloco de participante do DACTE (remetente, destinatário, expedidor, recebedor).
function daDactePart(titulo, g) {
  const ender = g ? Array.from(g.children).find((c) => /^ender/.test(c.localName)) : null;
  const r = (t) => `<span class="r" style="display:inline-block;width:52px">${t}</span>`;
  const linha = (a, b) => `<div style="display:flex;gap:6px;font-size:8.5px;margin:1px 0"><div style="flex:1.7">${a}</div><div style="flex:1">${b}</div></div>`;
  const v = (x) => daEsc(x || '');
  return `<div class="c" style="flex:1;padding:4px 5px;min-height:78px">
    <div style="font-size:8.5px">${r(titulo)}${v(daTxt(g, 'xNome'))}</div>
    <div style="font-size:8.5px">${r('ENDEREÇO')}${v([daEndereco(ender), daTxt(ender, 'xBairro')].filter(Boolean).join('. '))}</div>
    <div style="height:8px"></div>
    ${linha(`${r('MUNICÍPIO')}${v(daTxt(ender, 'xMun'))}`, `${r('CEP')}${v(daCep(daTxt(ender, 'CEP')))}`)}
    ${linha(`${r('CNPJ/CPF')}${v(daDocDe(g))}`, `${r('INSC. EST.')}${v(daTxt(g, 'IE'))}`)}
    ${linha(`${r('UF')}${v(daTxt(ender, 'UF'))}&nbsp;&nbsp;&nbsp;<span class="r" style="display:inline">PAÍS</span> ${g ? v(daTxt(ender, 'xPais') || 'Brasil') : ''}`, `${r('FONE')}${v(daFone(daTxt(g, 'fone')))}`)}
  </div>`;
}

function daMontarDacte(doc, extra) {
  const inf = daEl(doc, 'infCte');
  const ide = daFilho(inf, 'ide');
  const emit = daFilho(inf, 'emit'); const enderEmit = daFilho(emit, 'enderEmit');
  const rem = daFilho(inf, 'rem'); const exped = daFilho(inf, 'exped'); const receb = daFilho(inf, 'receb'); const dest = daFilho(inf, 'dest');
  const vPrest = daFilho(inf, 'vPrest');
  const impCte = daFilho(inf, 'imp');
  const icmsGrupo = daFilho(impCte, 'ICMS'); const icms = icmsGrupo ? icmsGrupo.firstElementChild : null;
  const ibsCte = daLerIbsCbs(daFilho(impCte, 'IBSCBS'));
  const norm = daFilho(inf, 'infCTeNorm'); const carga = daFilho(norm, 'infCarga');
  const compl = daFilho(inf, 'compl'); const fluxo = daFilho(compl, 'fluxo');
  const prot = daEl(doc, 'infProt');
  const chave = (inf.getAttribute('Id') || '').replace(/\D/g, '') || daTxt(prot, 'chCTe');
  const toma4 = daEl(ide, 'toma4');
  const codToma = daTxt(daEl(ide, 'toma3') || daEl(ide, 'toma03') || toma4, 'toma');
  const tomador = toma4 || { 0: rem, 1: exped, 2: receb, 3: dest }[codToma] || null;
  const protocolo = prot ? `${daTxt(prot, 'nProt')} ${daDataHora(daTxt(prot, 'dhRecbto'))}` : '';
  const qrCte = daTxt(daEl(doc, 'infCTeSupl'), 'qrCodCTe');

  const canhoto = `
  <div class="tit-sec" style="border-bottom:0">DECLARO QUE RECEBI OS VALORES DESTE CONHECIMENTO EM PERFEITO ESTADO PELO QUE DOU POR CUMPRIDO O PRESENTE CONTRATO DE TRANSPORTE</div>
  <div class="l">
    <div style="flex:2.6;display:flex;flex-direction:column">${daL(daCx('Nome', ''))}${daL(daCx('RG', ''))}</div>
    <div class="c" style="flex:2.5;display:flex;align-items:flex-end;justify-content:center"><span class="r" style="border-top:1px solid #000;padding:0 30px">ASSINATURA/CARIMBO</span></div>
    <div style="flex:2.2;display:flex;flex-direction:column">${daL(daCx('Término da prestação - data/hora', ''))}${daL(daCx('Início da prestação - data/hora', ''))}</div>
    <div class="c" style="flex:1.4;font-size:8px;line-height:1.6"><div style="text-align:center">CT-e</div>Nº&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;${daEsc(daTxt(ide, 'nCT'))}<br>SÉRIE&nbsp;&nbsp;${daEsc(daTxt(ide, 'serie'))}</div>
  </div>
  <div class="corte"></div>`;

  const cabecalho = `
  <div class="l">
    <div class="c" style="flex:3.6;padding:6px 6px;font-family:Arial,sans-serif;font-size:10.5px;line-height:1.75">
      <div style="text-align:center;font-family:'Courier New',monospace;font-weight:700;font-size:11px;margin-bottom:6px">${daEsc(daTxt(emit, 'xNome'))}</div>
      ${daEsc(daEndereco(enderEmit))} - ${daEsc(daTxt(enderEmit, 'xBairro'))}<br>${daEsc(daTxt(enderEmit, 'xMun'))} - ${daEsc(daTxt(enderEmit, 'UF'))}<br>CEP: ${daEsc(daCep(daTxt(enderEmit, 'CEP')))}<br>
      <span style="display:inline-block;width:52%">CNPJ: ${daEsc(daDocDe(emit))}</span>IE: ${daEsc(daTxt(emit, 'IE'))}
    </div>
    <div style="flex:3.9;display:flex;flex-direction:column">
      <div class="c" style="text-align:center;font-size:7.5px;padding:10px 4px">DOCUMENTO AUXILIAR DO CONHECIMENTO DE<br>TRANSPORTE ELETRÔNICO</div>
      ${daL(daCx('Modelo', '57', { flex: 0.6 }), daCx('Série', daTxt(ide, 'serie'), { flex: 0.5 }), daCx('Número', daTxt(ide, 'nCT'), { flex: 1, centro: true }), daCx('Fl.', '1/1', { flex: 0.6, centro: true }), daCx('Data e hora de emissão', daDataHora(daTxt(ide, 'dhEmi')), { flex: 2, centro: true }))}
      <div class="c" style="flex:1;padding:4px 8px">${daCodigoBarrasSvg(chave)}</div>
    </div>
    <div style="flex:1.8;display:flex;flex-direction:column">
      <div class="c" style="text-align:center;font-size:7.5px;padding:8px 3px">MODAL<br>${daEsc(DA_MODAL_CTE[daTxt(ide, 'modal')] || daTxt(ide, 'modal'))}</div>
      ${daL(daCx('Insc. SUFRAMA destinatário', daTxt(dest, 'ISUF'), { centro: true }))}
      <div class="c qrbox" style="flex:1" id="qrCte"></div>
    </div>
  </div>
  <div class="l">
    <div style="flex:3.6;display:flex;flex-direction:column">
      ${daL(daCx('Tipo do CT-e', DA_TP_CTE[daTxt(ide, 'tpCTe')] || daTxt(ide, 'tpCTe')), daCx('Tipo do serviço', DA_TP_SERV_CTE[daTxt(ide, 'tpServ')] || daTxt(ide, 'tpServ')))}
      ${daL(daCx('Indicador do CT-e globalizado', daTxt(ide, 'indGlobalizado') === '1' ? 'Sim' : 'Não'), daCx('Informações do CT-e globalizado', daTxt(daFilho(inf, 'infGlobalizado'), 'xObs')))}
    </div>
    <div style="flex:5.7;display:flex;flex-direction:column">
      ${daL(daCx('Chave de acesso', daChave(chave), { centro: true }))}
      <div class="c" style="flex:1;display:flex;align-items:center;justify-content:center;font-size:11px">Consulta em http://www.cte.fazenda.gov.br/portal</div>
    </div>
  </div>
  ${daL(daCx('Código fiscal de operações e prestações - natureza da operação', `${daTxt(ide, 'CFOP')} - ${daTxt(ide, 'natOp')}`, { flex: 3.6 }), daCx('Protocolo de autorização de uso', protocolo, { flex: 5.7 }))}
  ${daL(daCx('Início da prestação', `${daTxt(ide, 'UFIni')} - ${daTxt(ide, 'xMunIni')}`), daCx('Término da prestação', `${daTxt(ide, 'UFFim')} - ${daTxt(ide, 'xMunFim')}`))}`;

  const participantes = `
  ${daL(daDactePart('REMETENTE', rem), daDactePart('DESTINATÁRIO', dest))}
  ${daL(daDactePart('EXPEDIDOR', exped), daDactePart('RECEBEDOR', receb))}
  ${(() => {
    const ender = tomador ? Array.from(tomador.children).find((c) => /^ender/.test(c.localName)) : null;
    const r = (t) => `<span class="r" style="display:inline-block;width:80px">${t}</span>`;
    return `<div class="c" style="padding:4px 5px;font-size:8.5px;display:flex;gap:10px">
      <div style="flex:1">${r('TOMADOR DO SERVIÇO')}${daEsc(daTxt(tomador, 'xNome'))}<br>${r('ENDEREÇO')}${daEsc([daEndereco(ender), daTxt(ender, 'xBairro')].filter(Boolean).join('. '))}<br>${r('CNPJ/CPF')}${daEsc(daDocDe(tomador))}</div>
      <div style="flex:1;display:flex;flex-direction:column;justify-content:flex-end">
        <div style="display:flex;justify-content:space-between"><span>${r('MUNICÍPIO')}${daEsc(daTxt(ender, 'xMun'))}</span><span>${r('CEP').replace('width:80px', 'width:30px')}${daEsc(daCep(daTxt(ender, 'CEP')))}</span></div>
        <div style="display:flex;justify-content:space-between"><span>${r('INSC. EST.')}${daEsc(daTxt(tomador, 'IE'))}</span><span><span class="r" style="display:inline">UF</span> ${daEsc(daTxt(ender, 'UF'))} &nbsp;<span class="r" style="display:inline">PAÍS</span> ${daEsc(daTxt(ender, 'xPais') || 'Brasil')}<br><span class="r" style="display:inline">FONE</span> ${daEsc(daFone(daTxt(tomador, 'fone')))}</span></div>
      </div>
    </div>`;
  })()}`;

  // Quantidades da carga por tipo de medida.
  const qtd = { bruto: '', base: '', aferido: '', cubagem: '', volume: '' };
  daTodos(carga, 'infQ').forEach((q) => {
    const tp = daTxt(q, 'tpMed').toUpperCase(); const val = daQtd(daTxt(q, 'qCarga')); const un = daTxt(q, 'cUnid');
    if (un === '00' || /CUB|M3/.test(tp)) qtd.cubagem = val;
    else if (/AFER/.test(tp)) qtd.aferido = val;
    else if (/BASE/.test(tp)) qtd.base = val;
    else if (/BRUTO/.test(tp) || un === '01') qtd.bruto = val;
    else qtd.volume = daNum(daTxt(q, 'qCarga'), 4);
  });
  const cargaHtml = `
  ${daL(daCx('Produto predominante', daTxt(carga, 'proPred'), { flex: 3 }), daCx('Outras características da carga', daTxt(carga, 'xOutCat'), { flex: 3 }), daCx('Valor total da mercadoria', daNum(daTxt(carga, 'vCarga')), { flex: 3.3 }))}
  ${daL(daCx('Peso bruto (kg)', qtd.bruto, { centro: true }), daCx('Peso base de cálculo (kg)', qtd.base, { centro: true }), daCx('Peso aferido (kg)', qtd.aferido, { centro: true }), daCx('Cubagem (m³)', qtd.cubagem, { centro: true }), daCx('Qtd. volume (un)', qtd.volume, { centro: true }))}`;

  const comps = daTodos(vPrest, 'Comp');
  const colComp = (lista) => `<div class="c" style="flex:1;padding:2px 4px"><div style="display:flex;justify-content:space-between"><span class="r">NOME</span><span class="r">VALOR</span></div>${lista.map((c) => `<div style="display:flex;justify-content:space-between;font-family:Arial,sans-serif;font-size:6.5px"><span>${daEsc(daTxt(c, 'xNome'))}</span><span>${daEsc(daNum(daTxt(c, 'vComp')))}</span></div>`).join('')}</div>`;
  const prestacao = `
  <div class="tit-sec">Componentes do valor da prestação de serviço</div>
  <div class="l">
    ${colComp(comps.filter((_, i) => i % 3 === 0))}${colComp(comps.filter((_, i) => i % 3 === 1))}${colComp(comps.filter((_, i) => i % 3 === 2))}
    <div style="flex:1;display:flex;flex-direction:column">${daL(daCx('Valor total da prestação do serviço', daNum(daTxt(vPrest, 'vTPrest'))))}${daL(daCx('Valor a receber', daNum(daTxt(vPrest, 'vRec'))))}</div>
  </div>
  <div class="tit-sec">Informações relativas ao imposto</div>
  ${daL(daCx('Classificação tributária', daTxt(icms, 'CST') || (icms && icms.localName === 'ICMSSN' ? 'SN' : ''), { flex: 3 }), daCx('Base de cálculo', daNum(daTxt(icms, 'vBC')), { flex: 1.5 }), daCx('Alíq. ICMS', daNum(daTxt(icms, 'pICMS')), { flex: 1.5 }), daCx('Valor ICMS', daNum(daTxt(icms, 'vICMS')), { flex: 1.5 }), daCx('% Red. BC. calc', daNum(daTxt(icms, 'pRedBC') || '0'), { flex: 1.8 }))}
  ${ibsCte ? daL(daCx('CST / cClassTrib IBS/CBS', `${ibsCte.cst} / ${ibsCte.cClassTrib}`, { flex: 1.5 }), daCx('Base de cálculo IBS/CBS', daNum(ibsCte.vBC), { flex: 1.5 }), daCx(`IBS UF (${daNum(ibsCte.pIBSUF)}%)`, daNum(ibsCte.vIBSUF)), daCx(`IBS Mun. (${daNum(ibsCte.pIBSMun)}%)`, daNum(ibsCte.vIBSMun)), daCx(`CBS (${daNum(ibsCte.pCBS)}%)`, daNum(ibsCte.vCBS)), daCx('Valor total do DF-e', daNum(daTxt(impCte, 'vTotDFe') || daTxt(vPrest, 'vTPrest')), { flex: 1.5 })) : ''}`;

  const docs = [
    ...daTodos(daFilho(norm, 'infDoc'), 'infNFe').map((n) => ({ tipo: 'NF-e', num: daTxt(n, 'chave').slice(25, 34), chave: daTxt(n, 'chave') })),
    ...daTodos(daFilho(norm, 'infDoc'), 'infNF').map((n) => ({ tipo: 'NF', num: daTxt(n, 'nDoc'), chave: '' })),
    ...daTodos(daFilho(norm, 'infDoc'), 'infOutros').map((n) => ({ tipo: 'Outros', num: daTxt(n, 'nDoc'), chave: daTxt(n, 'descOutros') })),
  ];
  const colDocs = (lista) => `<div class="c" style="flex:1;min-height:90px;padding:2px 4px">
    <div style="display:flex;gap:10px"><span class="r" style="width:26px">TIPO</span><span class="r" style="width:50px">NÚM. NOTA</span><span class="r">CHAVE DE ACESSO NFE</span></div>
    ${lista.map((d) => `<div style="display:flex;gap:10px;font-family:Arial,sans-serif;font-size:6.5px"><span style="width:26px">${daEsc(d.tipo)}</span><span style="width:50px">${daEsc(d.num)}</span><span>${daEsc(d.chave)}</span></div>`).join('')}
  </div>`;
  const documentos = `
  <div class="tit-sec">Documentos originários</div>
  ${daL(colDocs(docs.filter((_, i) => i % 2 === 0)), colDocs(docs.filter((_, i) => i % 2 === 1)))}
  <div class="tit-sec">Previsão do fluxo da carga</div>
  ${daL(daCx('Sigla ou código int. da filial/porto/estação/aeroporto de origem', daTxt(fluxo, 'xOrig')), daCx('Sigla ou código int. da filial/porto/estação/aeroporto de passagem', daTodos(fluxo, 'xPass').map((p) => p.textContent.trim()).join(', ')), daCx('Sigla ou código int. da filial/porto/estação/aeroporto de destino', daTxt(fluxo, 'xDest')))}`;

  const obsTexto = [daTxt(compl, 'xObs'), ...daTodos(compl, 'ObsCont').map((o) => `${o.getAttribute('xCampo') || ''}: ${daTxt(o, 'xTexto')}`)].filter(Boolean).join('\n');
  const rodo = daEl(norm, 'rodo');
  const final = `
  <div class="tit-sec">Observações gerais</div>
  <div class="c" style="min-height:52px;font-family:Arial,sans-serif;font-size:7px;white-space:pre-wrap">${daEsc(obsTexto)}</div>
  <div class="tit-sec">Informações específicas do modal ${daEsc((DA_MODAL_CTE[daTxt(ide, 'modal')] || '').toLowerCase())}</div>
  ${daL(daCx('RNTRC da empresa', daTxt(rodo, 'RNTRC'), { flex: 2 }), daCx('', '', { flex: 1 }))}
  ${daL('<div class="tit-sec" style="flex:2">Uso exclusivo do emissor do CT-e</div>', '<div class="tit-sec" style="flex:1">Reservado ao fisco</div>')}
  ${daL(daCx('', '', { flex: 2, estilo: 'min-height:30px' }), daCx('', '', { flex: 1 }))}`;

  const corpo = `<div class="folha cx">${daMarca(daTxt(ide, 'tpAmb'), daTxt(prot, 'cStat'), !!prot)}
    ${canhoto}${cabecalho}${participantes}${cargaHtml}${prestacao}${documentos}${final}
    <div class="rodape">Gerado pelo Capivara Estoque a partir do XML · ${daEsc(prot ? `${daTxt(prot, 'cStat')} - ${daTxt(prot, 'xMotivo')}` : 'XML sem protocolo')}</div>
  </div>`;
  return daPagina(`DACTE ${daTxt(ide, 'nCT')} - ${daTxt(emit, 'xNome')}`, corpo, { ...extra, css: DA_CSS_CAIXAS, scripts: daQrScript('qrCte', qrCte) });
}

// ---------------------------------------------------------------------------
// DANFSe v2.0 (Sistema Nacional NFS-e), no mesmo leiaute do documento gerado
// pelo portal nacional: cabeçalho com município e ambiente, chave e QR Code,
// Prestador, Tomador, Destinatário/Intermediário, Serviço Prestado,
// Tributação Municipal (ISSQN), Tributação Federal (exceto CBS), Tributação
// IBS/CBS, Valor Total, Informações Complementares e o canhoto de
// cientificação no rodapé.
// ---------------------------------------------------------------------------
const DA_UF_IBGE = { 11: 'RO', 12: 'AC', 13: 'AM', 14: 'RR', 15: 'PA', 16: 'AP', 17: 'TO', 21: 'MA', 22: 'PI', 23: 'CE', 24: 'RN', 25: 'PB', 26: 'PE', 27: 'AL', 28: 'SE', 29: 'BA', 31: 'MG', 32: 'ES', 33: 'RJ', 35: 'SP', 41: 'PR', 42: 'SC', 43: 'RS', 50: 'MS', 51: 'MT', 52: 'GO', 53: 'DF' };
const DA_NFSE_TRIB_ISSQN = { 1: 'Operação Tributável', 2: 'Imunidade', 3: 'Exportação de Serviço', 4: 'Não Incidência' };
const DA_NFSE_RET_ISSQN = { 1: 'Não Retido', 2: 'Retido pelo Tomador', 3: 'Retido pelo Intermediário' };
const DA_NFSE_SIMPLES = { 1: 'Não Optante', 2: 'Optante - Microempreendedor Individual (MEI)', 3: 'Optante - Microempresa ou Empresa de Pequeno Porte (ME/EPP)' };
const DA_NFSE_REG_SN = {
  1: 'Regime de apuração dos tributos federais e municipal pelo Simples Nacional',
  2: 'Regime de apuração dos tributos federais pelo SN e o ISSQN pela NFS-e conforme respectiva legislação municipal do tributo',
  3: 'Regime de apuração dos tributos federais e municipal pela NFS-e conforme respectivas legislações federal e municipal de cada tributo',
};
const DA_NFSE_TP_EMIT = { 1: 'Prestador', 2: 'Tomador', 3: 'Intermediário' };
const DA_NFSE_RET_PISCOFINS = { 0: 'PIS/COFINS/CSLL Não Retidos' };

const DA_CSS_NFSE = `
  .nfse{font-family:Arial,Helvetica,sans-serif;font-size:8px;padding:5mm 6mm;display:flex;flex-direction:column}
  .nfse .moldura{border:1px solid #000;padding:6px 8px 6px;flex:1;display:flex;flex-direction:column}
  .nfse .topo{display:grid;grid-template-columns:30% 1fr 30%;align-items:center;padding-bottom:6px}
  .nfse .logo{display:flex;align-items:center;gap:5px}
  .nfse .logo b{font-size:25px;font-weight:900;letter-spacing:-1px;color:#2e8b3d;line-height:1}
  .nfse .logo b i{font-style:normal;color:#1f4e9c}
  .nfse .logo span{font-size:8.5px;color:#666;line-height:1.1}
  .nfse .tit{text-align:center;font-size:11px;font-weight:700;line-height:1.3}
  .nfse .mun{font-size:10px;line-height:1.25}
  .nfse .mun small{display:block;font-size:7px}
  .nfse .ln{display:grid;grid-template-columns:repeat(4,1fr);column-gap:6px;row-gap:4px;padding:3px 0}
  .nfse .bl{border-top:1px solid #000;padding:0 0 3px;margin:0}
  .nfse .tsec{background:#e8e8e8;font-size:9px;font-weight:700;text-transform:uppercase;padding:2px 4px;align-self:start}
  .nfse .f b{display:block;font-size:7.3px;font-weight:700;text-transform:none}
  .nfse .f span{display:block;font-size:8.3px;word-break:break-word;white-space:pre-wrap;min-height:10px}
  .nfse .f.upper b{text-transform:uppercase;font-size:7.8px}
  .nfse .f.cinza{background:#e8e8e8;padding:1px 4px}
  .nfse .s2{grid-column:span 2}.nfse .s3{grid-column:span 3}.nfse .s4{grid-column:span 4}
  .nfse .ident{display:grid;grid-template-columns:1fr 150px;gap:8px}
  .nfse .ident .ln{grid-template-columns:repeat(3,1fr)}
  .nfse .qr{text-align:left;font-size:7px;line-height:1.25;padding-top:2px}
  .nfse .qr #qrNfse{width:64px;height:64px;margin:0 auto 3px}
  .nfse .qr svg{display:block;width:64px;height:64px}
  .nfse .faixa{border-top:1px solid #000;text-align:center;font-size:8.5px;padding:1px 0}
  .nfse .canhoto{display:grid;grid-template-columns:26% 26% 1fr;border:1px solid #000;margin-top:auto;min-height:34px}
  .nfse .canhoto div{padding:3px 5px;font-size:7.5px}
  .nfse .canhoto div+div{border-left:1px solid #000}
  .nfse .canhoto b{display:block;font-size:7.3px}
  .nfse .compl{font-size:8px;white-space:pre-wrap;padding:4px 0 8px}
  .nfse .rodape{text-align:right;font-size:6.5px;color:#777;margin-top:3px}
  @media print{.nfse{min-height:297mm}}`;

const daNfseVazio = (v) => (v === undefined || v === null || String(v).trim() === '' ? '-' : v);
function daNfseCampo(rotulo, valor, { span = 1, upper = false, cinza = false, ibge = '' } = {}) {
  const cls = ['f', span > 1 ? `s${span}` : '', upper ? 'upper' : '', cinza ? 'cinza' : ''].filter(Boolean).join(' ');
  // data-ibge: o nome do município é buscado na API pública do IBGE ao abrir.
  return `<div class="${cls}"><b>${daEsc(rotulo)}</b><span${ibge ? ` data-ibge="${daEsc(ibge)}"` : ''}>${daEsc(daNfseVazio(valor))}</span></div>`;
}
const daNfseTitulo = (t) => `<div class="tsec">${daEsc(t)}</div>`;
const daNfseLinha = (...itens) => `<div class="ln">${itens.join('')}</div>`;
const daNfseMoeda = (v) => (v === '' || v == null ? '' : `R$ ${daNum(v)}`);
const daNfsePct = (v) => (v === '' || v == null ? '' : `${daNum(v)}%`);
const daNfseJunta = (...v) => v.map(daNfseVazio).join(' / ');
// Formatos usados no DANFSe: código de tributação 07.01.01, NBS 1.1403.10.00,
// IBGE 15.01402 e CEP 66.919-560.
function daNfseCodTrib(v) { const d = String(v || '').replace(/\D/g, ''); return d.length === 6 ? d.replace(/^(\d{2})(\d{2})(\d{2})$/, '$1.$2.$3') : (v || ''); }
function daNfseNbs(v) { const d = String(v || '').replace(/\D/g, ''); return d.length === 9 ? d.replace(/^(\d)(\d{4})(\d{2})(\d{2})$/, '$1.$2.$3.$4') : (v || ''); }
function daNfseIbge(v) { const d = String(v || '').replace(/\D/g, ''); return d.length === 7 ? `${d.slice(0, 2)}.${d.slice(2)}` : (v || ''); }
function daNfseCep(v) { const d = String(v || '').replace(/\D/g, ''); return d.length === 8 ? d.replace(/^(\d{2})(\d{3})(\d{3})$/, '$1.$2-$3') : (v || ''); }
// Primeiro valor não vazio entre várias tags (o leiaute do grupo IBS/CBS da
// NFS-e ainda varia entre versões).
function daNfseQualquer(grupos, ...tags) {
  for (const g of grupos) for (const t of tags) { const v = daTxt(g, t); if (v) return v; }
  return '';
}

// Dados de uma parte (prestador, tomador, intermediário). Os nomes de
// município vêm do próprio XML (local de emissão, prestação, incidência).
function daNfseParte(g, nomes) {
  const end = daFilho(g, 'end') || daFilho(g, 'enderNac');
  const endNac = daFilho(end, 'endNac') || end;
  const endExt = daFilho(end, 'endExt');
  const cMun = daTxt(endNac, 'cMun');
  const uf = daTxt(endNac, 'UF') || DA_UF_IBGE[String(cMun).slice(0, 2)] || '';
  return {
    doc: daDocDe(g) || daTxt(g, 'NIF'), im: daTxt(g, 'IM'), fone: daFone(daTxt(g, 'fone')),
    nome: daTxt(g, 'xNome'), email: daTxt(g, 'email').toUpperCase(),
    endereco: [daEndereco(end), daTxt(end, 'xBairro')].filter(Boolean).join(', '),
    municipio: endExt ? daTxt(endExt, 'xCidade') : (nomes[cMun] || ''), uf: endExt ? daTxt(endExt, 'cPais') : uf,
    ibge: daNfseIbge(cMun), cMun, cep: daNfseCep(daTxt(endNac, 'CEP')) || daTxt(endExt, 'cEndPost'),
  };
}
function daNfseBlocoParte(titulo, p, extras = '') {
  return `<div class="bl">
    ${daNfseLinha(daNfseTitulo(titulo), daNfseCampo('CNPJ / CPF / NIF', p.doc), daNfseCampo('Indicador Municipal (Inscrição)', p.im), daNfseCampo('Telefone', p.fone))}
    ${daNfseLinha(daNfseCampo('Nome / Nome Empresarial', p.nome, { span: 2 }), daNfseCampo('Município / Sigla UF', p.municipio || p.uf ? `${daNfseVazio(p.municipio)} / ${daNfseVazio(p.uf)}` : '', { ibge: p.municipio ? '' : p.cMun }), daNfseCampo('Código IBGE / CEP', p.ibge || p.cep ? daNfseJunta(p.ibge, p.cep) : ''))}
    ${daNfseLinha(daNfseCampo('Endereço', p.endereco, { span: 2 }), daNfseCampo('E-mail', p.email, { span: 2 }))}
    ${extras}
  </div>`;
}

function daMontarDanfse(doc, extra) {
  const inf = daEl(doc, 'infNFSe');
  const dps = daEl(inf, 'infDPS');
  const emit = daFilho(inf, 'emit'); const prest = daFilho(dps, 'prest');
  const toma = daFilho(dps, 'toma'); const interm = daFilho(dps, 'interm'); const destOp = daFilho(dps, 'dest');
  const serv = daFilho(dps, 'serv'); const cServ = daFilho(serv, 'cServ'); const locPrest = daFilho(serv, 'locPrest');
  const valoresNf = daFilho(inf, 'valores'); const valoresDps = daFilho(dps, 'valores');
  const trib = daFilho(valoresDps, 'trib');
  const tribMun = daFilho(trib, 'tribMun'); const tribFed = daFilho(trib, 'tribFed');
  const piscofins = daFilho(tribFed, 'piscofins'); const totTrib = daFilho(trib, 'totTrib');
  const regTrib = daFilho(prest, 'regTrib');
  const descontos = daFilho(valoresDps, 'vDescCondIncond');
  const ibsGrupos = daTodos(inf, 'IBSCBS');
  const chave = (inf.getAttribute('Id') || '').replace(/\D/g, '');
  const nNFSe = daTxt(inf, 'nNFSe');

  const nomes = {};
  [['cLocEmi', 'xLocEmi', dps], ['cLocIncid', 'xLocIncid', inf], ['cLocPrestacao', 'xLocPrestacao', serv]].forEach(([c, x, onde]) => {
    const cod = daTxt(onde, c); const nome = daTxt(inf, x);
    if (cod && nome) nomes[cod] = nome;
  });
  const ufDe = (cMun) => DA_UF_IBGE[String(cMun || '').slice(0, 2)] || '';

  // Prestador: dados da NFS-e (emit) completados pelos do prestador da DPS.
  const pe = daNfseParte(emit, nomes); const pp = daNfseParte(prest, nomes);
  const prestador = Object.fromEntries(Object.keys(pe).map((k) => [k, pe[k] || pp[k]]));
  const cLocEmi = daTxt(dps, 'cLocEmi') || daTxt(daFilho(emit, 'enderNac'), 'cMun');
  const municipioEmissao = [daTxt(inf, 'xLocEmi'), ufDe(cLocEmi)].filter(Boolean).join(' - ');

  // Valores
  const vServ = daTxt(valoresDps, 'vServ');
  const tpRet = daTxt(tribMun, 'tpRetISSQN');
  const vISSQN = daTxt(valoresNf, 'vISSQN');
  const vRetIRRF = daTxt(tribFed, 'vRetIRRF'); const vRetCP = daTxt(tribFed, 'vRetCP'); const vRetCSLL = daTxt(tribFed, 'vRetCSLL');
  const totalRet = daTxt(valoresNf, 'vTotalRet') || (() => {
    const t = [vRetIRRF, vRetCP, vRetCSLL, tpRet && tpRet !== '1' ? vISSQN : ''].reduce((s, v) => s + (Number(v) || 0), 0);
    return t ? String(t) : '';
  })();
  const retPisCofins = daTxt(piscofins, 'tpRetPisCofins');
  const vLiq = daTxt(valoresNf, 'vLiq');

  // IBS/CBS
  const vIBS = daNfseQualquer(ibsGrupos, 'vIBSTot', 'vIBS');
  const vCBS = daNfseQualquer(ibsGrupos, 'vCBS');
  const totalIbsCbs = (Number(vIBS) || 0) + (Number(vCBS) || 0);
  const vTotNF = daNfseQualquer(ibsGrupos, 'vTotNF');
  const cLocIncIbs = daNfseQualquer(ibsGrupos, 'cLocalidadeIncid', 'cLocIncid');
  const liquidoMaisIbs = vTotNF || String((Number(vLiq) || 0) + totalIbsCbs);

  // Totais aproximados (Lei 12.741/2012): em valor ou em percentual.
  const vTot = daFilho(totTrib, 'vTotTrib'); const pTot = daFilho(totTrib, 'pTotTrib');
  const aprox = (v, p) => (daTxt(vTot, v) ? daNfseMoeda(daTxt(vTot, v)) : (daTxt(pTot, p) ? daNfsePct(daTxt(pTot, p)) : '-'));
  const totSN = daTxt(totTrib, 'pTotTribSN');
  const textoTotais = totSN
    ? `Totais aproximados dos Tributos cfe. Lei n° 12.741/2012: Simples Nacional: ${daNfsePct(totSN)};`
    : `Totais aproximados dos Tributos cfe. Lei n° 12.741/2012: Federais: ${aprox('vTotTribFed', 'pTotTribFed')}; Estaduais: ${aprox('vTotTribEst', 'pTotTribEst')}; Municipais: ${aprox('vTotTribMun', 'pTotTribMun')};`;
  const complementares = [daTxt(dps, 'xInfComp') || daTxt(serv, 'xInfComp'), daTxt(inf, 'xOutInf'), textoTotais].filter(Boolean).join('\n\n');

  const situacao = { 100: 'NFS-e Gerada', 101: 'NFS-e de Substituição Gerada', 102: 'NFS-e de Decisão Judicial', 103: 'NFS-e Avulsa' }[daTxt(inf, 'cStat')] || daTxt(inf, 'cStat');
  const localPrest = daTxt(locPrest, 'cPaisPrestacao')
    ? daNfseJunta('', '', daTxt(locPrest, 'cPaisPrestacao'))
    : daNfseJunta(daTxt(inf, 'xLocPrestacao') || nomes[daTxt(locPrest, 'cLocPrestacao')], ufDe(daTxt(locPrest, 'cLocPrestacao')), '');
  const incidencia = daNfseJunta(daTxt(inf, 'xLocIncid'), ufDe(daTxt(inf, 'cLocIncid')), daTxt(tribMun, 'cPaisResult'));
  const tpAmb = daTxt(dps, 'tpAmb');
  const urlConsulta = chave ? `https://www.nfse.gov.br/ConsultaPublica/?tpc=1&chave=${chave}` : '';

  const corpo = `<div class="folha nfse">
    ${tpAmb === '2' ? '<div class="marca">NFS-e SEM VALIDADE JURÍDICA</div>' : ''}
    <div class="moldura">
    <div class="topo">
      <div class="logo"><b>NFS<i>e</i></b><span>Nota Fiscal de<br>Serviço eletrônica</span></div>
      <div class="tit">DANFSe v2.0<br>Documento Auxiliar da NFS-e</div>
      <div class="mun">Município: ${daEsc(municipioEmissao || '-')}<small>Ambiente Gerador: ${daEsc(daNfseVazio(daTxt(inf, 'ambGer')))}</small><small>Tipo de Ambiente: ${daEsc(daNfseVazio(tpAmb))}</small></div>
    </div>
    <div class="bl ident">
      <div>
        ${daNfseCampo('Chave de Acesso da NFS-e', chave, { upper: true })}
        <div class="ln">
          ${daNfseCampo('Número da NFS-e', nNFSe, { upper: true })}
          ${daNfseCampo('Competência da NFS-e', daData(daTxt(dps, 'dCompet')), { upper: true })}
          ${daNfseCampo('Data e Hora da emissão da NFS-e', daDataHora(daTxt(inf, 'dhProc')), { upper: true })}
          ${daNfseCampo('Número da DPS', daTxt(dps, 'nDPS'), { upper: true })}
          ${daNfseCampo('Série da DPS', daTxt(dps, 'serie'), { upper: true })}
          ${daNfseCampo('Data e Hora da emissão da DPS', daDataHora(daTxt(dps, 'dhEmi')), { upper: true })}
          ${daNfseCampo('Emitente da NFS-e', DA_NFSE_TP_EMIT[daTxt(dps, 'tpEmit')] || daTxt(dps, 'tpEmit'), { upper: true, cinza: true })}
          ${daNfseCampo('Situação da NFS-e', situacao, { upper: true })}
          ${daNfseCampo('Finalidade', daNfseQualquer(ibsGrupos, 'finNFSe'), { upper: true })}
        </div>
      </div>
      <div class="qr"><div id="qrNfse"></div>A autenticidade desta NFS-e pode ser verificada pela leitura deste código QR ou pela consulta da chave de acesso no portal nacional da NFS-e</div>
    </div>
    ${daNfseBlocoParte('Prestador / Fornecedor', prestador, daNfseLinha(
    daNfseCampo('Simples Nacional na Data de Competência', DA_NFSE_SIMPLES[daTxt(regTrib, 'opSimpNac')] || daTxt(regTrib, 'opSimpNac')),
    daNfseCampo('Regime de Apuração Tributária pelo SN', DA_NFSE_REG_SN[daTxt(regTrib, 'regApTribSN')] || daTxt(regTrib, 'regApTribSN'), { span: 3 })))}
    ${toma ? daNfseBlocoParte('Tomador / Adquirente', daNfseParte(toma, nomes)) : '<div class="faixa">TOMADOR / ADQUIRENTE NÃO IDENTIFICADO NA NFS-e</div>'}
    ${destOp ? daNfseBlocoParte('Destinatário da Operação', daNfseParte(destOp, nomes)) : '<div class="faixa">DESTINATÁRIO DA OPERAÇÃO NÃO IDENTIFICADO NA NFS-e</div>'}
    ${interm ? daNfseBlocoParte('Intermediário da Operação', daNfseParte(interm, nomes)) : '<div class="faixa">INTERMEDIÁRIO DA OPERAÇÃO NÃO IDENTIFICADO NA NFS-e</div>'}
    <div class="bl">
      ${daNfseLinha(daNfseTitulo('Serviço Prestado'),
    daNfseCampo('Código de Tributação Nacional/Municipal', daNfseJunta(daNfseCodTrib(daTxt(cServ, 'cTribNac')), daTxt(cServ, 'cTribMun'))),
    daNfseCampo('Código da NBS', daNfseNbs(daTxt(cServ, 'cNBS'))),
    daNfseCampo('Local da Prestação / Sigla UF / País', localPrest))}
      ${daNfseLinha(`<div class="f s4"><span>${daEsc((daTxt(inf, 'xTribNac') || '').toUpperCase())}</span></div>`)}
      ${daNfseLinha(daNfseCampo('Descrição do Serviço', daTxt(cServ, 'xDescServ'), { span: 4 }))}
    </div>
    <div class="bl">
      ${daNfseLinha(daNfseTitulo('Tributação Municipal (ISSQN)'),
    daNfseCampo('Tipo de Tributação do ISSQN', DA_NFSE_TRIB_ISSQN[daTxt(tribMun, 'tribISSQN')] || daTxt(tribMun, 'tribISSQN')),
    daNfseCampo('Município / Sigla UF / País de Incidência do ISSQN', incidencia, { span: 2 }))}
      ${daNfseLinha(daNfseCampo('BC ISSQN', daNfseMoeda(daTxt(valoresNf, 'vBC'))),
    daNfseCampo('Alíquota Aplicada', daNfsePct(daTxt(valoresNf, 'pAliqAplic') || daTxt(tribMun, 'pAliq'))),
    daNfseCampo('Retenção do ISSQN', DA_NFSE_RET_ISSQN[tpRet] || tpRet),
    daNfseCampo('ISSQN Apurado', daNfseMoeda(vISSQN)))}
    </div>
    <div class="bl">
      ${daNfseLinha(daNfseTitulo('Tributação Federal (exceto CBS)'),
    daNfseCampo('IRRF', daNfseMoeda(vRetIRRF)),
    daNfseCampo('Contribuição Previdenciária - Retida', daNfseMoeda(vRetCP)),
    daNfseCampo('Contribuições Sociais - Retidas', daNfseMoeda(vRetCSLL)))}
      ${daNfseLinha(daNfseCampo('PIS - Débito Apuração Própria', retPisCofins === '1' ? '' : daNfseMoeda(daTxt(piscofins, 'vPis'))),
    daNfseCampo('COFINS - Débito Apuração Própria', retPisCofins === '1' ? '' : daNfseMoeda(daTxt(piscofins, 'vCofins'))),
    daNfseCampo('Descrição Contrib. Sociais - Retidas', retPisCofins ? `${retPisCofins}${DA_NFSE_RET_PISCOFINS[retPisCofins] ? ` - ${DA_NFSE_RET_PISCOFINS[retPisCofins]}` : ''}` : '', { span: 2 }))}
    </div>
    <div class="bl">
      ${daNfseLinha(daNfseTitulo('Tributação IBS/CBS'),
    daNfseCampo('CST / cClassTrib', daNfseJunta(daNfseQualquer(ibsGrupos, 'CST'), daNfseQualquer(ibsGrupos, 'cClassTrib'))),
    daNfseCampo('Indicador de Operação / Código IBGE Incidência / Município Incidência / Sigla UF', daNfseJunta(daNfseQualquer(ibsGrupos, 'cIndOp'), daNfseIbge(cLocIncIbs), daNfseQualquer(ibsGrupos, 'xLocalidadeIncid', 'xLocIncid') || nomes[cLocIncIbs], ufDe(cLocIncIbs)), { span: 2 }))}
      ${daNfseLinha(daNfseCampo('Exclusões e Reduções da Base de Cálculo', daNfseMoeda(daNfseQualquer(ibsGrupos, 'vCalcReeRepRes', 'vDedRed') || '0')),
    daNfseCampo('Base de Cálculo Após Exclusões e Reduções', daNfseMoeda(daNfseQualquer(ibsGrupos, 'vBC'))),
    daNfseCampo('Red. Alíquota IBS / Red. Alíquota CBS', daNfseJunta(daNfsePct(daNfseQualquer(ibsGrupos, 'pRedAliqUF')), daNfsePct(daNfseQualquer(ibsGrupos, 'pRedAliqMun')), daNfsePct(daNfseQualquer(ibsGrupos, 'pRedAliqCBS')))),
    daNfseCampo('Alíquota - IBS UF / IBS Mun', daNfseJunta(daNfsePct(daNfseQualquer(ibsGrupos, 'pIBSUF')), daNfsePct(daNfseQualquer(ibsGrupos, 'pIBSMun')))))}
      ${daNfseLinha(daNfseCampo('Alíq. Efetiva Municipal - IBS', daNfsePct(daNfseQualquer(ibsGrupos, 'pAliqEfetMun'))),
    daNfseCampo('Valor Apurado Municipal - IBS', daNfseMoeda(daNfseQualquer(ibsGrupos, 'vIBSMun'))),
    daNfseCampo('Alíq. Efetiva Estadual - IBS', daNfsePct(daNfseQualquer(ibsGrupos, 'pAliqEfetUF'))),
    daNfseCampo('Valor Apurado Estadual - IBS', daNfseMoeda(daNfseQualquer(ibsGrupos, 'vIBSUF'))))}
      ${daNfseLinha(daNfseCampo('Valor Total Apurado - IBS', daNfseMoeda(vIBS)),
    daNfseCampo('Alíquota - CBS', daNfsePct(daNfseQualquer(ibsGrupos, 'pCBS'))),
    daNfseCampo('Alíquota Efetiva - CBS', daNfsePct(daNfseQualquer(ibsGrupos, 'pAliqEfetCBS'))),
    daNfseCampo('Valor Total Apurado - CBS', daNfseMoeda(vCBS)))}
    </div>
    <div class="bl">
      ${daNfseLinha(daNfseTitulo('Valor Total da NFS-e'),
    daNfseCampo('Valor da Operação / Serviço', daNfseMoeda(vServ), { upper: true }),
    daNfseCampo('Desconto Incondicionado', daNfseMoeda(daTxt(descontos, 'vDescIncond'))),
    daNfseCampo('Desconto Condicionado', daNfseMoeda(daTxt(descontos, 'vDescCond'))))}
      ${daNfseLinha(daNfseCampo('Total das Retenções (ISSQN / Federais)', daNfseMoeda(totalRet)),
    daNfseCampo('Valor Líquido da NFS-e', daNfseMoeda(vLiq), { upper: true }),
    daNfseCampo('Total do IBS/CBS', daNfseMoeda(String(totalIbsCbs))),
    daNfseCampo('Valor Líquido da NFS-e + IBS/CBS', daNfseMoeda(liquidoMaisIbs), { upper: true, cinza: true }))}
    </div>
    <div class="bl">
      ${daNfseLinha(`<div class="tsec s2">Informações Complementares</div>`)}
      <div class="compl">${daEsc(complementares)}</div>
    </div>
    <div class="canhoto">
      <div><b>DATA CIENTIFICAÇÃO:</b></div>
      <div><b>IDENTIFICAÇÃO E ASSINATURA</b></div>
      <div><b>N° NFS-e / CHAVE NFS-e</b>${daEsc(`${nNFSe} / ${chave}`)}</div>
    </div>
    </div>
    <div class="rodape">Gerado pelo Capivara Estoque a partir do XML</div>
  </div>`;
  // QR Code da consulta pública (biblioteca carregada só nesta aba).
  const scripts = urlConsulta ? `<script src="https://cdn.jsdelivr.net/npm/qrcode-generator@1.4.4/qrcode.js"><\/script>
<script>try{var q=qrcode(0,'M');q.addData(${JSON.stringify(urlConsulta)});q.make();document.getElementById('qrNfse').innerHTML=q.createSvgTag({cellSize:2,margin:0,scalable:true});}catch(e){}<\/script>` : '';
  // Municípios que o XML só traz pelo código: nome pela API pública do IBGE.
  const scriptsIbge = `<script>document.querySelectorAll('[data-ibge]').forEach(function(el){var uf=el.textContent.split(' / ')[1]||'-';fetch('https://servicodados.ibge.gov.br/api/v1/localidades/municipios/'+el.dataset.ibge).then(function(r){return r.json();}).then(function(m){if(m&&m.nome)el.textContent=m.nome+' / '+uf;}).catch(function(){});});<\/script>`;
  return daPagina(`DANFSe ${nNFSe} - ${prestador.nome}`, corpo, { ...extra, css: DA_CSS_NFSE, scripts: scripts + scriptsIbge });
}

// Devolve a página HTML do documento auxiliar, ou null se o XML não for de
// um tipo conhecido (aí o "Visualizar" segue mostrando o arquivo como está).
function gerarDocumentoAuxiliarHtml(textoXml, extra = {}) {
  const doc = new DOMParser().parseFromString(textoXml, 'application/xml');
  if (doc.getElementsByTagName('parsererror').length) return null;
  // CT-e primeiro: ele também tem grupos infNFe (as notas que transporta).
  if (daEl(doc, 'infCte') && daEl(doc, 'ide')) return daMontarDacte(doc, extra);
  if (daFilho(daEl(doc, 'infNFe'), 'ide')) return daMontarDanfe(doc, extra);
  if (daEl(doc, 'resNFe')) return daMontarResumoNfe(doc, extra);
  if (daEl(doc, 'infNFSe')) return daMontarDanfse(doc, extra);
  return null;
}
window.gerarDocumentoAuxiliarHtml=gerarDocumentoAuxiliarHtml;
})();
