/* Financeiro — boletos e remessa de pagamentos (CNAB 240, Multipag Bradesco)
   - ler(texto): linha digitável (47 bancário / 48 arrecadação) ou código de barras (44) → dados do boleto, com os
     dígitos verificadores conferidos (módulo 10 / 11), o fator de vencimento (com o reinício de 22/02/2025) e o valor.
   - remessa(dados): monta o arquivo CNAB 240 de pagamento (FEBRABAN 240, base do Multipag Bradesco):
       títulos de cobrança: segmento J + J-52 (forma 30 = boleto do próprio banco, 31 = outros bancos);
       contas de concessionárias e tributos com código de barras: segmento O (forma 11).
   - retorno(texto): lê o arquivo de retorno (segmentos J e O) → por título: ocorrências, data e valor pagos.
   Carregado sob demanda pelo módulo Financeiro (index.html). Também roda no Node (testes). */
(function (raiz) {
  'use strict';
  const dig = s => String(s == null ? '' : s).replace(/\D/g, '');

  /* ---------------- dígitos verificadores ---------------- */
  function mod10(n) { let s = 0, p = 2;
    for (let i = n.length - 1; i >= 0; i--) { let r = Number(n[i]) * p; s += r > 9 ? Math.floor(r / 10) + (r % 10) : r; p = p === 2 ? 1 : 2; }
    return (10 - (s % 10)) % 10; }
  /* DV geral do boleto bancário (posição 5): pesos 2..9; resto 0, 1 ou 10 → 1 */
  function mod11Banco(n) { let s = 0, p = 2;
    for (let i = n.length - 1; i >= 0; i--) { s += Number(n[i]) * p; p = p === 9 ? 2 : p + 1; }
    const r = 11 - (s % 11); return (r === 0 || r === 10 || r === 11) ? 1 : r; }
  /* arrecadação, módulo 11: resto 0 ou 1 → 0; resto 10 → 1 */
  function mod11Arrec(n) { let s = 0, p = 2;
    for (let i = n.length - 1; i >= 0; i--) { s += Number(n[i]) * p; p = p === 9 ? 2 : p + 1; }
    const r = s % 11; return (r === 0 || r === 1) ? 0 : r === 10 ? 1 : 11 - r; }

  const BANCOS = { '001': 'Banco do Brasil', '003': 'Banco da Amazônia', '004': 'Banco do Nordeste', '021': 'Banestes', '033': 'Santander',
    '037': 'Banpará', '041': 'Banrisul', '047': 'Banese', '070': 'BRB', '077': 'Inter', '085': 'Ailos', '097': 'Credisis', '104': 'Caixa',
    '133': 'Cresol', '136': 'Unicred', '208': 'BTG Pactual', '212': 'Banco Original', '237': 'Bradesco', '260': 'Nu Pagamentos',
    '290': 'PagSeguro', '323': 'Mercado Pago', '336': 'C6 Bank', '341': 'Itaú', '389': 'Mercantil do Brasil', '399': 'HSBC', '422': 'Safra',
    '623': 'Pan', '633': 'Rendimento', '655': 'Votorantim', '707': 'Daycoval', '745': 'Citibank', '748': 'Sicredi', '756': 'Sicoob' };
  const SEGMENTOS = { '1': 'Prefeitura', '2': 'Saneamento', '3': 'Energia elétrica e gás', '4': 'Telecomunicações', '5': 'Órgão governamental',
    '6': 'Carnê / demais empresas', '7': 'Multa de trânsito', '9': 'Uso do banco' };

  const iso = d => d.getUTCFullYear() + '-' + String(d.getUTCMonth() + 1).padStart(2, '0') + '-' + String(d.getUTCDate()).padStart(2, '0');
  const somaDias = (base, n) => { const d = new Date(base + 'T00:00:00Z'); d.setUTCDate(d.getUTCDate() + n); return iso(d); };
  /* fator de vencimento: base 07/10/1997; em 22/02/2025 o fator voltou para 1000. Fica a data mais próxima de hoje. */
  function vencimentoDoFator(f, hoje) {
    f = Number(f); if (!f) return null;
    const a = somaDias('1997-10-07', f), b = f >= 1000 ? somaDias('2025-02-22', f - 1000) : null;
    if (!b) return a;
    const h = new Date((hoje || iso(new Date())) + 'T00:00:00Z').getTime(), da = Math.abs(new Date(a + 'T00:00:00Z') - h), db = Math.abs(new Date(b + 'T00:00:00Z') - h);
    return db < da ? b : a; }

  function lerBancario(cod, linha, hoje) {
    if (mod11Banco(cod.slice(0, 4) + cod.slice(5)) !== Number(cod[4])) return { ok: false, erro: 'Dígito verificador geral do código de barras não confere.' };
    const banco = cod.slice(0, 3), valor = Number(cod.slice(9, 19)) / 100;
    return { ok: true, tipo: 'bancario', codigo: cod, linha: linha || linhaBancaria(cod), banco, bancoNome: BANCOS[banco] || ('Banco ' + banco),
      moeda: cod[3], valor, vencimento: vencimentoDoFator(cod.slice(5, 9), hoje) }; }
  function linhaBancaria(cod) {
    const c1 = cod.slice(0, 4) + cod.slice(19, 24), c2 = cod.slice(24, 34), c3 = cod.slice(34, 44);
    return c1 + mod10(c1) + c2 + mod10(c2) + c3 + mod10(c3) + cod[4] + cod.slice(5, 19); }
  function lerArrecadacao(cod, linha) {
    const idv = cod[2]; if (!'6789'.includes(idv)) return { ok: false, erro: 'Código de arrecadação com identificador de valor inválido.' };
    const m = (idv === '6' || idv === '7') ? mod10 : mod11Arrec;
    if (m(cod.slice(0, 3) + cod.slice(4)) !== Number(cod[3])) return { ok: false, erro: 'Dígito verificador geral do código de arrecadação não confere.' };
    const valorReal = idv === '6' || idv === '8';
    let l = linha; if (!l) { l = ''; for (let i = 0; i < 4; i++) { const b = cod.slice(i * 11, i * 11 + 11); l += b + m(b); } }
    return { ok: true, tipo: 'arrecadacao', codigo: cod, linha: l, banco: null, segmento: cod[1], bancoNome: SEGMENTOS[cod[1]] || 'Arrecadação',
      valor: valorReal ? Number(cod.slice(4, 15)) / 100 : null, valorReferencia: !valorReal, vencimento: null }; }

  function ler(texto, hoje) {
    const d = dig(texto);
    if (!d) return { ok: false, erro: 'Informe a linha digitável ou o código de barras.' };
    if (d.length === 44) return d[0] === '8' ? lerArrecadacao(d) : lerBancario(d, null, hoje);
    if (d.length === 47) {
      const campos = [[0, 9], [10, 20], [21, 31]];
      for (let i = 0; i < 3; i++) { const [a, b] = campos[i]; if (mod10(d.slice(a, b)) !== Number(d[b])) return { ok: false, erro: `Dígito do ${i + 1}º campo da linha digitável não confere: confira a digitação.` }; }
      const cod = d.slice(0, 4) + d[32] + d.slice(33, 47) + d.slice(4, 9) + d.slice(10, 20) + d.slice(21, 31);
      return lerBancario(cod, d, hoje); }
    if (d.length === 48) {
      if (d[0] !== '8') return { ok: false, erro: 'Linha de 48 dígitos precisa começar com 8 (conta de consumo / tributo).' };
      const m = (d[2] === '6' || d[2] === '7') ? mod10 : mod11Arrec; let cod = '';
      for (let i = 0; i < 4; i++) { const b = d.slice(i * 12, i * 12 + 11); if (m(b) !== Number(d[i * 12 + 11])) return { ok: false, erro: `Dígito do ${i + 1}º bloco não confere: confira a digitação.` }; cod += b; }
      return lerArrecadacao(cod, d); }
    return { ok: false, erro: `São ${d.length} dígitos: a linha digitável tem 47 (boleto) ou 48 (conta de consumo/tributo); o código de barras tem 44.` }; }

  /* ---------------- CNAB 240 ---------------- */
  const semAcento = s => String(s == null ? '' : s).normalize('NFD').replace(/[̀-ͯ]/g, '').replace(/[^\x20-\x7E]/g, ' ');
  const X = (v, n) => semAcento(v).toUpperCase().slice(0, n).padEnd(n, ' ');
  const N = (v, n) => { const s = dig(v); return (s.length > n ? s.slice(-n) : s.padStart(n, '0')); };
  const B = n => ' '.repeat(n);
  const centavos = v => Math.round(Number(v || 0) * 100);
  const ddmmaaaa = s => { const m = String(s || '').match(/^(\d{4})-(\d{2})-(\d{2})/); return m ? m[3] + m[2] + m[1] : '00000000'; };
  const tipoInsc = d => d.length === 14 ? '2' : d.length === 11 ? '1' : '0';
  function reg(partes, nome) { const l = partes.join(''); if (l.length !== 240) throw new Error(`Registro ${nome} com ${l.length} posições (esperado 240).`); return l; }

  /* dados: {conta:{banco,empresa_cnpj,empresa_nome,agencia,agencia_dv,conta,conta_dv,convenio,endereco,numero,complemento,cidade,cep,uf,
             layout_arquivo,layout_lote_titulos,layout_lote_tributos}, nsa, dataPagamento:'AAAA-MM-DD', agora: Date,
             itens:[{titulo_id,valor,fornecedor_nome,fornecedor_cnpj,boleto_codigo,boleto_tipo,boleto_banco,boleto_valor,boleto_vencimento,vencimento}]} */
  function remessa(dados) {
    const c = dados.conta, banco = N(c.banco || '237', 3), cnpj = dig(c.empresa_cnpj), agora = dados.agora || new Date();
    const dtGer = String(agora.getDate()).padStart(2, '0') + String(agora.getMonth() + 1).padStart(2, '0') + agora.getFullYear();
    const hrGer = String(agora.getHours()).padStart(2, '0') + String(agora.getMinutes()).padStart(2, '0') + String(agora.getSeconds()).padStart(2, '0');
    const emp = [tipoInsc(cnpj), N(cnpj, 14), X(c.convenio, 20), N(c.agencia, 5), X(c.agencia_dv, 1), N(c.conta, 12), X(c.conta_dv, 1), B(1), X(c.empresa_nome, 30)];
    const endereco = [X(c.endereco, 30), N(c.numero, 5), X(c.complemento, 15), X(c.cidade, 20), N(dig(c.cep).slice(0, 5), 5), N(dig(c.cep).slice(5, 8), 3), X(c.uf, 2)];
    const linhas = [];
    linhas.push(reg([banco, '0000', '0', B(9), ...emp, X(banco === '237' ? 'BANCO BRADESCO S.A.' : 'BANCO', 30), B(10), '1', dtGer, hrGer,
      N(dados.nsa, 6), N(c.layout_arquivo || '089', 3), '01600', B(20), B(20), B(29)], 'header de arquivo'));
    const dataPag = ddmmaaaa(dados.dataPagamento);
    const grupos = [
      { nome: 'Boletos do próprio banco', servico: '20', forma: '30', layout: c.layout_lote_titulos || '040', seg: 'J', itens: dados.itens.filter(i => i.boleto_tipo === 'bancario' && i.boleto_codigo.slice(0, 3) === banco) },
      { nome: 'Boletos de outros bancos', servico: '20', forma: '31', layout: c.layout_lote_titulos || '040', seg: 'J', itens: dados.itens.filter(i => i.boleto_tipo === 'bancario' && i.boleto_codigo.slice(0, 3) !== banco) },
      { nome: 'Contas e tributos com código de barras', servico: '22', forma: '11', layout: c.layout_lote_tributos || '012', seg: 'O', itens: dados.itens.filter(i => i.boleto_tipo === 'arrecadacao') }
    ].filter(g => g.itens.length);
    let nLote = 0; const resumo = [];
    for (const g of grupos) {
      nLote++; const L = N(nLote, 4); let seq = 0, total = 0;
      linhas.push(reg([banco, L, '1', 'C', g.servico, g.forma, N(g.layout, 3), B(1), ...emp, B(40), ...endereco,
        g.seg === 'O' ? '01' + B(6) : B(8), B(10)], 'header de lote'));
      for (const it of g.itens) {
        const vPag = centavos(it.valor); total += vPag; const seu = 'T' + String(it.titulo_id).padStart(9, '0');
        const venc = ddmmaaaa(it.boleto_vencimento || it.vencimento);
        if (g.seg === 'J') {
          const vTit = centavos(Number(it.boleto_valor) > 0 ? it.boleto_valor : it.valor);
          linhas.push(reg([banco, L, '3', N(++seq, 5), 'J', '0', '00', N(it.boleto_codigo, 44), X(it.fornecedor_nome, 30), venc,
            N(vTit, 15), N(0, 15), N(0, 15), dataPag, N(vPag, 15), N(0, 15), X(seu, 20), B(20), '09', B(6), B(10)], 'segmento J'));
          const fc = dig(it.fornecedor_cnpj);
          linhas.push(reg([banco, L, '3', N(++seq, 5), 'J', '0', '00', '52', tipoInsc(cnpj), N(cnpj, 15), X(c.empresa_nome, 40),
            tipoInsc(fc), N(fc, 15), X(it.fornecedor_nome, 40), '0', N(0, 15), B(40), B(53)], 'segmento J-52'));
        } else {
          linhas.push(reg([banco, L, '3', N(++seq, 5), 'O', '0', '00', N(it.boleto_codigo, 44), X(it.fornecedor_nome, 30), venc, dataPag,
            N(vPag, 15), X(seu, 20), B(20), B(68), B(10)], 'segmento O'));
        }
      }
      linhas.push(reg([banco, L, '5', B(9), N(seq + 2, 6), N(total, 18), N(0, 18), N(0, 6), B(165), B(10)], 'trailer de lote'));
      resumo.push({ lote: nLote, nome: g.nome, forma: g.forma, quantidade: g.itens.length, total: total / 100 });
    }
    linhas.push(reg([banco, '9999', '9', B(9), N(nLote, 6), N(linhas.length + 1, 6), N(0, 6), B(205)], 'trailer de arquivo'));
    return { texto: linhas.join('\r\n') + '\r\n', linhas: linhas.length, lotes: resumo,
      nome: `PG${dtGer.slice(0, 4)}${N(dados.nsa, 6).slice(-2)}.REM` }; }

  /* ---------------- retorno ---------------- */
  const OCORRENCIAS = { '00': 'Pago (crédito ou débito efetivado)', '01': 'Insuficiência de fundos', '02': 'Crédito ou débito cancelado pelo pagador',
    '03': 'Débito autorizado pela agência — efetuado', 'AA': 'Controle inválido', 'AB': 'Tipo de operação inválido', 'AC': 'Tipo de serviço inválido',
    'AD': 'Forma de lançamento inválida', 'AE': 'Tipo/número de inscrição inválido', 'AF': 'Código do convênio inválido', 'AG': 'Agência/conta/DV inválido',
    'AH': 'Número sequencial do registro no lote inválido', 'AI': 'Código de segmento de detalhe inválido', 'AJ': 'Tipo de movimento inválido',
    'AM': 'Data de lançamento inválida', 'AN': 'Data de vencimento inválida', 'AP': 'Valor do lançamento inválido', 'BD': 'Pagamento agendado',
    'BE': 'Agendamento alterado', 'BF': 'Agendamento excluído', 'CA': 'Código de barras: código do banco inválido', 'CB': 'Código de barras: código da moeda inválido',
    'CC': 'Código de barras: dígito verificador geral inválido', 'CD': 'Código de barras: valor do título divergente/inválido', 'CE': 'Pagamento de tributo não pode ser efetuado após a data limite',
    'CF': 'Valor do título inválido', 'CG': 'Valor do título fora do intervalo permitido', 'HA': 'Lote não aceito', 'HB': 'Inscrição da empresa inválida para o contrato',
    'HC': 'Convênio com a empresa inexistente/inválido', 'HD': 'Agência/conta corrente da empresa inexistente/inválida', 'HE': 'Tipo de serviço inválido para o contrato',
    'HF': 'Conta corrente da empresa com saldo insuficiente', 'TA': 'Lote não aceito — totais do lote com diferença', 'ZA': 'Agência/conta do favorecido substituída' };
  const ocorrenciaTexto = oc => String(oc || '').trim().match(/.{1,2}/g)?.filter(x => x.trim()).map(c => `${c} — ${OCORRENCIAS[c] || 'ver manual do banco'}`).join('; ') || '';
  const iso8 = s => /^\d{8}$/.test(s) && s !== '00000000' ? s.slice(4, 8) + '-' + s.slice(2, 4) + '-' + s.slice(0, 2) : null;

  function retorno(texto) {
    const ls = String(texto || '').split(/\r?\n/).map(l => l.replace(/\r$/, '')).filter(l => l.trim());
    if (!ls.length || ls[0].length < 240 || ls[0][7] !== '0') throw new Error('Não parece um arquivo de retorno CNAB 240 (o 1º registro deve ser o header de arquivo).');
    const h = ls[0]; const out = { banco: h.slice(0, 3), cnpj: h.slice(18, 32), nsa: Number(h.slice(157, 163)) || null,
      codigo: h[142], geracao: iso8(h.slice(143, 151)), itens: [], lotes: [] };
    for (const l of ls) {
      if (l.length < 240) continue;
      if (l[7] === '1') out.lotes.push({ lote: l.slice(3, 7), forma: l.slice(11, 13), ocorrencias: l.slice(230, 240).trim() });
      if (l[7] !== '3') continue;
      const seg = l[13];
      if (seg === 'J' && l.slice(17, 19) !== '52') {
        const seu = l.slice(182, 202).trim();
        out.itens.push({ segmento: 'J', seu_numero: seu, titulo_id: /^T\d+$/.test(seu) ? Number(seu.slice(1)) : null, codigo: l.slice(17, 61),
          favorecido: l.slice(61, 91).trim(), pago_em: iso8(l.slice(144, 152)), valor_pago: Number(l.slice(152, 167)) / 100, ocorrencias: l.slice(230, 240).trim() });
      } else if (seg === 'O') {
        const seu = l.slice(122, 142).trim();
        out.itens.push({ segmento: 'O', seu_numero: seu, titulo_id: /^T\d+$/.test(seu) ? Number(seu.slice(1)) : null, codigo: l.slice(17, 61),
          favorecido: l.slice(61, 91).trim(), pago_em: iso8(l.slice(99, 107)), valor_pago: Number(l.slice(107, 122)) / 100, ocorrencias: l.slice(230, 240).trim() });
      }
    }
    return out; }

  const api = { ler, remessa, retorno, ocorrenciaTexto, OCORRENCIAS, BANCOS, linhaBancaria, vencimentoDoFator, mod10, mod11Banco, mod11Arrec };
  if (typeof module === 'object' && module.exports) module.exports = api;
  raiz.FIN_BOLETO = api;
})(typeof window !== 'undefined' ? window : globalThis);
