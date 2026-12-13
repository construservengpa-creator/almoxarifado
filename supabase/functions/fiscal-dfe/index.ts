// Módulo Fiscal do Estoque: notas fiscais recebidas, direto do Ambiente Nacional, com o certificado A1 de cada
// empresa (NF-e e CT-e pela Distribuição DF-e da SEFAZ / AN, NFS-e pelo ADN — nfse.gov.br), manifestação do
// destinatário da NF-e e download do XML completo depois da ciência.
//
// Ações (POST JSON):
//   { acao: "salvar_certificado", cnpj, uf, tipos, pfxBase64, senha }  — administrador
//   { acao: "remover_certificado", cnpj }                              — administrador
//   { acao: "buscar", cnpj? }                    — leitor do módulo Fiscal: consulta o Ambiente Nacional
//   { acao: "manifestar", id, tpEvento, justificativa? }  — gestor fiscal: ciência (210210), confirmação (210200),
//                                                  desconhecimento (210220), operação não realizada (210240)
//   { acao: "baixar_xml", id }                   — leitor: pede o XML completo da NF-e pela chave (consChNFe)
//   { acao: "automaticas" }                      — leitor: roda já as manifestações automáticas (também rodam depois de cada busca)
//   { acao: "agendado" }                         — pg_cron, com o cabeçalho x-fiscal-agendamento (segredo no Vault)
//   CBS (API de Apuração Assistida da Receita — cbs.ts; SQL: scripts/fiscal_fase2.sql):
//   { acao: "cbs_salvar_credencial", cnpjBase, clientId, clientSecret, ambiente }  — administrador (testa o token)
//   { acao: "cbs_remover_credencial", cnpjBase }                                   — administrador
//   { acao: "cbs_solicitar", cnpjBase, api: "creditos" | "debitos" | "ambas" }     — gestor fiscal (até 4/dia por API)
//   { acao: "cbs_atualizar" }                    — gestor fiscal: confere as solicitações em andamento e importa as prontas
//   POST ?cbs_webhook=1 { tiqueteSolicitacao }   — aviso da Receita (sem autenticação): só dispara a conferência pela API
//
// SQL: scripts/fiscal_fase1.sql (tabelas fiscal_*, consolidação em fiscal_notas por gatilho).
// Publicar no projeto do Estoque com verify_jwt = false (o agendamento não tem login; o token é conferido aqui):
//   supabase functions deploy fiscal-dfe --no-verify-jwt
// NF-e, CT-e e eventos usam um cliente TLS próprio (tls.ts): a SEFAZ pede o certificado por renegociação TLS.
// Secret opcional: DFE_CA_PEM (raízes extras, em PEM).
import { createClient, type SupabaseClient } from "jsr:@supabase/supabase-js@2";
import { abrirPfx, type Credencial } from "./certificado.ts";
import { consultarAdn, consultarChaveNFe, consultarSefaz, encerrarConexoes, enviarEventoNFe, inicioAdn, iniciarExecucao, type Lote } from "./distribuicao.ts";
import { type Documento, interpretarCTe, interpretarNFe, interpretarNFSe } from "./leitura.ts";
import { EVENTOS, lerRetornoEvento, montarEvento } from "./manifestacao.ts";
import { type AmbienteCbs, type CredCbs, ErroCbs, abrirSolicitacao, baixarRetorno, situacaoSolicitacao, tokenCbs } from "./cbs.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const ANON = Deno.env.get("SUPABASE_ANON_KEY")!;
const SERVICE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const TEMPO_MAXIMO_MS = 110_000;   // para de abrir consultas novas depois disso (limite da Edge Function)
const LOTES_POR_CONSULTA = 40;      // no máximo 40 × 50 documentos por empresa/ambiente em cada execução
const DOCUMENTOS_POR_EXECUCAO = 1000; // a Edge Function tem pouca CPU: o resto fica para a próxima execução
const TIPOS = ["nfe", "cte", "nfse"] as const;
type Tipo = typeof TIPOS[number];

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, content-type, apikey, x-client-info, x-fiscal-agendamento",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
const falha = (contexto: string, e: unknown) => {
  console.error(contexto, e);
  return json({ error: "Erro interno no módulo Fiscal (" + contexto + "). Tente de novo ou avise o administrador." }, 500);
};
const msgErro = (e: unknown) => (e instanceof Error ? e.message : String(e)).slice(0, 300);

class ErroUsuario extends Error {}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  // a Receita confere com HEAD se o endereço do aviso (webhook) responde antes de aceitar a solicitação
  if (req.method === "HEAD") return new Response(null, { status: 200 });
  if (req.method !== "POST") return json({ error: "Use POST." }, 405);
  const admin = createClient(SUPABASE_URL, SERVICE, { auth: { persistSession: false } });

  // ---------------------------------------------------------------- aviso da Receita (webhook da API da CBS)
  if (new URL(req.url).searchParams.get("cbs_webhook")) {
    try {
      // deno-lint-ignore no-explicit-any
      const aviso: any = await req.json().catch(() => ({}));
      const tiq = String(aviso?.tiqueteSolicitacao ?? "");
      if (tiq) {
        const { data: s } = await admin.from("fiscal_cbs_solicitacoes").select("*").eq("tiquete", tiq).maybeSingle();
        if (s) await processarSolicitacao(admin, s);
      } else {
        await processarPendentes(admin); // aviso de erro vem sem o tíquete: confere as que estão em andamento
      }
    } catch (e) { console.error("cbs webhook", e); }
    return json({ ok: true });
  }

  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { return json({ error: "JSON inválido." }, 400); }
  const acao = String(body.acao ?? "");

  iniciarExecucao();
  try {
    // ---------------------------------------------------------------- agendamento (pg_cron)
    if (acao === "agendado") {
      const segredo = req.headers.get("x-fiscal-agendamento") ?? "";
      const { data: ok } = await admin.rpc("fiscal_confere_agendamento", { p_segredo: segredo });
      if (!ok) return json({ error: "Não autorizado." }, 401);
      const cbs = await processarPendentes(admin).catch((e) => { console.error("cbs agendado", e); return null; });
      const { data: cfg } = await admin.from("fiscal_config").select("busca_automatica").eq("id", true).single();
      if (!cfg?.busca_automatica) return json({ ok: true, mensagem: "Busca automática desligada.", cbs });
      const inicioAg = Date.now();
      const consultas = await buscarTudo(admin, null);
      return json({ consultas, automaticas: await manifestacoesAutomaticas(admin, inicioAg), cbs });
    }

    // ---------------------------------------------------------------- usuário logado
    const token = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
    if (!token) return json({ error: "Faça login novamente." }, 401);
    const { data: u, error: uErr } = await admin.auth.getUser(token);
    if (uErr || !u?.user) return json({ error: "Login inválido ou expirado." }, 401);
    const { data: perfil } = await admin.from("profiles").select("id, nome, email, papel, ativo").eq("id", u.user.id).single();
    if (!perfil?.ativo) return json({ error: "Usuário inativo." }, 403);
    const nome = String(perfil.nome || perfil.email || "Usuário");
    const usuario = createClient(SUPABASE_URL, ANON, {
      auth: { persistSession: false },
      global: { headers: { Authorization: `Bearer ${token}` } },
    });

    if (acao === "cbs_salvar_credencial" || acao === "cbs_remover_credencial") {
      if (perfil.papel !== "admin") return json({ error: "Apenas administradores gerenciam a credencial da Receita." }, 403);
      const cnpjBase = String(body.cnpjBase ?? "").replace(/\D/g, "").slice(0, 8);
      if (!/^\d{8}$/.test(cnpjBase)) return json({ error: "CNPJ inválido." }, 400);
      if (acao === "cbs_remover_credencial") {
        const { error } = await admin.rpc("fiscal_cbs_remover_credencial", { p_cnpj_base: cnpjBase });
        if (error) return falha("remoção da credencial", error);
        return json({ ok: true });
      }
      const clientId = String(body.clientId ?? "").trim();
      const clientSecret = String(body.clientSecret ?? "").trim();
      const ambiente: AmbienteCbs = body.ambiente === "restrita" ? "restrita" : "producao";
      if (!clientId || !clientSecret) return json({ error: "Informe o client_id e o client_secret da credencial." }, 400);
      if (clientId.length > 300 || clientSecret.length > 1000) return json({ error: "Credencial inválida." }, 400);
      try { await tokenCbs({ clientId, clientSecret, ambiente }); } catch (e) { return json({ error: msgErro(e) }, 400); }
      const { error } = await admin.rpc("fiscal_cbs_salvar_credencial", {
        p_cnpj_base: cnpjBase, p_ambiente: ambiente, p_client_id: clientId, p_client_secret: clientSecret,
        p_teste: "Token obtido com sucesso.", p_usuario: nome,
      });
      if (error) return falha("gravação da credencial", error);
      return json({ ok: true });
    }

    if (acao === "salvar_certificado" || acao === "remover_certificado") {
      if (perfil.papel !== "admin") return json({ error: "Apenas administradores gerenciam os certificados." }, 403);
      const cnpj = String(body.cnpj ?? "").replace(/\D/g, "");
      if (!/^\d{14}$/.test(cnpj)) return json({ error: "CNPJ inválido." }, 400);
      if (acao === "remover_certificado") {
        const { error } = await admin.rpc("fiscal_remover_credencial", { p_cnpj: cnpj });
        if (error) return falha("remoção do certificado", error);
        return json({ ok: true });
      }
      const pfx = String(body.pfxBase64 ?? "");
      const senha = String(body.senha ?? "");
      if (!pfx) return json({ error: "Selecione o arquivo do certificado (.pfx)." }, 400);
      if (pfx.length > 200_000) return json({ error: "Arquivo grande demais para um certificado A1." }, 400);
      const uf = /^\d{2}$/.test(String(body.uf ?? "")) ? String(body.uf) : "15";
      const tipos = (Array.isArray(body.tipos) ? body.tipos : TIPOS).map(String).filter((t) => (TIPOS as readonly string[]).includes(t));
      let cred: Credencial;
      try { cred = abrirPfx(pfx, senha); } catch (e) { return json({ error: msgErro(e) }, 400); }
      if (cred.validade.getTime() < Date.now()) return json({ error: `Certificado vencido em ${cred.validade.toLocaleDateString("pt-BR")}.` }, 400);
      const avisos: string[] = [];
      if (cred.cnpj && cred.cnpj.slice(0, 8) !== cnpj.slice(0, 8)) {
        avisos.push(`O certificado é do CNPJ ${cred.cnpj}, de outra empresa: a SEFAZ só entrega as notas e aceita a manifestação com o certificado da própria empresa (mesma raiz de CNPJ).`);
      }
      const { error } = await admin.rpc("fiscal_salvar_credencial", {
        p_cnpj: cnpj, p_uf: uf, p_tipos: tipos.length ? tipos : [...TIPOS], p_pfx_base64: pfx, p_senha: senha,
        p_titular: cred.titular, p_cnpj_certificado: cred.cnpj, p_validade: cred.validade.toISOString(), p_usuario: nome,
      });
      if (error) return falha("gravação do certificado", error);
      return json({ ok: true, titular: cred.titular, cnpjCertificado: cred.cnpj, validade: cred.validade, avisos });
    }

    const { data: leitor } = await usuario.rpc("fiscal_leitor");
    if (!leitor) return json({ error: "Seu perfil não tem acesso ao módulo Fiscal." }, 403);

    if (acao === "buscar") {
      const inicioB = Date.now();
      const cnpj = body.cnpj ? String(body.cnpj).replace(/\D/g, "") : null;
      const consultas = await buscarTudo(admin, cnpj);
      return json({ consultas, automaticas: await manifestacoesAutomaticas(admin, inicioB) });
    }

    if (acao === "automaticas") {
      return json({ automaticas: await manifestacoesAutomaticas(admin, Date.now()) });
    }

    if (acao === "manifestar") {
      const { data: gestor } = await usuario.rpc("fiscal_gestor");
      if (!gestor) return json({ error: "Apenas o gestor fiscal faz a manifestação." }, 403);
      return json(await manifestar(admin, Number(body.id), String(body.tpEvento ?? ""), String(body.justificativa ?? ""), perfil.id, nome));
    }

    if (acao === "cbs_solicitar" || acao === "cbs_atualizar") {
      const { data: gestor } = await usuario.rpc("fiscal_gestor");
      if (!gestor) return json({ error: "Apenas o gestor fiscal consulta a apuração da CBS." }, 403);
      if (acao === "cbs_atualizar") return json(await processarPendentes(admin));
      const cnpjBase = String(body.cnpjBase ?? "").replace(/\D/g, "").slice(0, 8);
      const apis = body.api === "debitos" ? ["debitos"] : body.api === "creditos" ? ["creditos"] : ["creditos", "debitos"];
      const resultados = [];
      for (const api of apis) resultados.push(await solicitarCbs(admin, cnpjBase, api as "creditos" | "debitos", nome));
      return json({ resultados });
    }

    if (acao === "baixar_xml") {
      return json(await baixarXml(admin, Number(body.id)));
    }

    return json({ error: "Ação desconhecida." }, 400);
  } catch (e) {
    if (e instanceof ErroUsuario) return json({ error: e.message }, 400);
    return falha(acao || "requisição", e);
  } finally {
    encerrarConexoes();
  }
});

// ------------------------------------------------------------------------------------------------
// Certificado de uma empresa (ou de outra do mesmo grupo com a mesma raiz de CNPJ).
type CredEmpresa = { cred: Credencial; uf: string; cnpj: string };

async function credencialDe(admin: SupabaseClient, cnpj: string): Promise<CredEmpresa> {
  let alvo = cnpj;
  const { data: exato } = await admin.from("fiscal_certificados").select("cnpj").eq("cnpj", cnpj).eq("ativo", true).maybeSingle();
  if (!exato) {
    const { data: raiz } = await admin.from("fiscal_certificados").select("cnpj").like("cnpj", cnpj.slice(0, 8) + "%").eq("ativo", true).limit(1);
    if (!raiz?.length) throw new ErroUsuario(`Nenhum certificado cadastrado para o CNPJ ${cnpj} (Fiscal › Certificados).`);
    alvo = raiz[0].cnpj;
  }
  const { data: cr, error } = await admin.rpc("fiscal_ler_credencial", { p_cnpj: alvo }).single();
  // deno-lint-ignore no-explicit-any
  const c = cr as any;
  if (error || !c?.pfx_base64) throw new ErroUsuario("Certificado não encontrado no Vault.");
  let cred: Credencial;
  try { cred = abrirPfx(c.pfx_base64, c.senha ?? ""); } catch (e) { throw new ErroUsuario(msgErro(e)); }
  if (cred.validade.getTime() < Date.now()) throw new ErroUsuario(`Certificado vencido em ${cred.validade.toLocaleDateString("pt-BR")}.`);
  return { cred, uf: c.uf ?? "15", cnpj: alvo };
}

// ------------------------------------------------------------------------------------------------
// Manifestação do destinatário.
async function manifestar(admin: SupabaseClient, id: number, tpEvento: string, justificativa: string, usuarioId: string, nome: string) {
  if (!EVENTOS[tpEvento]) throw new ErroUsuario("Tipo de manifestação inválido.");
  const { data: nota } = await admin.from("fiscal_notas")
    .select("id, tipo, chave, cnpj_interessado, cnpj_destinatario, situacao, tem_xml, manifestacao").eq("id", id).maybeSingle();
  if (!nota) throw new ErroUsuario("Nota não encontrada.");
  if (nota.tipo !== "nfe") throw new ErroUsuario("A manifestação do destinatário é só para NF-e.");
  if (nota.situacao === "cancelada" && tpEvento !== "210220") throw new ErroUsuario("A nota foi cancelada pelo emitente.");
  // o evento vai no CNPJ do destinatário da nota (a empresa consultada, ou a filial que consta na nota)
  const dest = String(nota.cnpj_destinatario ?? "").replace(/\D/g, "");
  const cnpjEvento = dest.length === 14 && dest.slice(0, 8) === nota.cnpj_interessado.slice(0, 8) ? dest : nota.cnpj_interessado;
  const { cred, uf, cnpj: cnpjCert } = await credencialDe(admin, cnpjEvento);

  const ev = montarEvento(cred, { cnpj: cnpjEvento, chave: nota.chave, tpEvento, justificativa });
  let ret;
  try {
    ret = lerRetornoEvento(await enviarEventoNFe(cred, ev.envEvento), ev.xmlEvento);
  } catch (e) {
    throw new ErroUsuario("Falha na conexão com a SEFAZ: " + msgErro(e));
  }
  const { error: insErr } = await admin.from("fiscal_manifestacoes").insert({
    nota_id: id, tp_evento: tpEvento, justificativa: tpEvento === "210240" ? justificativa.trim() : null,
    ok: ret.ok, cstat: ret.cStat, xmotivo: ret.xMotivo, protocolo: ret.protocolo,
    registrado_em: ret.dhRegistro, xml_proc: ret.procEvento ?? ret.xmlRetorno, usuario_id: usuarioId, usuario_nome: nome,
  });
  if (insErr) console.error("fiscal_manifestacoes", insErr);
  if (!ret.ok) return { ok: false, cStat: ret.cStat, mensagem: `SEFAZ ${ret.cStat}: ${ret.xMotivo}` };
  await admin.rpc("fiscal_aplicar_eventos", { p_nota_id: id });

  // com a ciência (ou a confirmação), a SEFAZ libera o XML completo
  let xml: { ok: boolean; mensagem: string } | null = null;
  if (!nota.tem_xml && (tpEvento === "210210" || tpEvento === "210200")) {
    try { xml = await baixarXmlCom(admin, { cred, uf, cnpj: cnpjCert }, nota.chave, nota.cnpj_interessado); } catch (e) { xml = { ok: false, mensagem: msgErro(e) }; }
  }
  return { ok: true, cStat: ret.cStat, protocolo: ret.protocolo, mensagem: ret.xMotivo, xml };
}

// ------------------------------------------------------------------------------------------------
// Manifestações automáticas (configuráveis em fiscal_config), depois de cada busca e na ação "automaticas":
//   * ciência da operação (210210) nas NF-e recebidas sem manifestação — libera o XML completo, baixado em seguida;
//   * confirmação da operação (210200), conforme fiscal_config.confirmacao_automatica: 'entrada' (padrão) nas NF-e com
//     entrada lançada no estoque; 'recebimento' em toda NF-e recebida sem manifestação conclusiva; 'nao' nunca;
//   * nova tentativa de baixar o XML das NF-e com ciência/confirmação que ainda estão só com o resumo.
// Desconhecimento (210220) e operação não realizada (210240) continuam manuais: dependem de alguém afirmar que a
// compra não existe ou não aconteceu. Só a nota em que a empresa do grupo é a destinatária recebe manifestação.
// Uma tentativa recusada pela SEFAZ não se repete por 24 h (a manifestação manual continua disponível).
const AUTO_POR_EXECUCAO = 15;
const AUTO_NOME = "Automático";
type ResultadoAuto = { ciencia: number; confirmacao: number; xml: number; erros: { id: number; numero: string | null; etapa: string; mensagem: string }[] };

async function manifestacoesAutomaticas(admin: SupabaseClient, inicio: number): Promise<ResultadoAuto | null> {
  const r: ResultadoAuto = { ciencia: 0, confirmacao: 0, xml: 0, erros: [] };
  const { data: cfg, error: cfgErr } = await admin.from("fiscal_config").select("*").eq("id", true).maybeSingle();
  if (cfgErr || !cfg) return null;
  // deno-lint-ignore no-explicit-any
  const c = cfg as any;
  const ciencia = c.ciencia_automatica !== false && c.ciencia_automatica !== undefined;
  const modoConf: string = ["entrada", "recebimento"].includes(c.confirmacao_automatica) ? c.confirmacao_automatica : "nao";
  if (!ciencia && modoConf === "nao") return r;
  const tempoOk = () => Date.now() - inicio < TEMPO_MAXIMO_MS + 20_000;

  // recusas nas últimas 24 h (não insiste)
  const desde = new Date(Date.now() - 864e5).toISOString();
  const { data: recusas } = await admin.from("fiscal_manifestacoes").select("nota_id, tp_evento").eq("ok", false).gte("criado_em", desde);
  const recusou = new Set((recusas ?? []).map((x) => `${x.nota_id}|${x.tp_evento}`));
  // deno-lint-ignore no-explicit-any
  const ehDestinatario = (n: any) => String(n.cnpj_destinatario ?? "").replace(/\D/g, "").slice(0, 8) === String(n.cnpj_interessado ?? "").slice(0, 8);
  const campos = "id, numero, cnpj_interessado, cnpj_destinatario, manifestacao, tem_xml, entrada";

  // deno-lint-ignore no-explicit-any
  const rodar = async (lista: any[], tp: string, etapa: string, conta: "ciencia" | "confirmacao") => {
    for (const n of lista) {
      if (!tempoOk()) return;
      if (!ehDestinatario(n) || recusou.has(`${n.id}|${tp}`)) continue;
      try {
        // deno-lint-ignore no-explicit-any
        const res: any = await manifestar(admin, n.id, tp, "", null as unknown as string, AUTO_NOME);
        if (res.ok) { r[conta]++; if (res.xml?.ok) r.xml++; }
        else r.erros.push({ id: n.id, numero: n.numero, etapa, mensagem: res.mensagem });
      } catch (e) { r.erros.push({ id: n.id, numero: n.numero, etapa, mensagem: msgErro(e) }); }
    }
  };

  if (modoConf !== "nao") {
    let q = admin.from("fiscal_notas").select(campos).eq("tipo", "nfe").eq("situacao", "autorizada")
      .or("manifestacao.is.null,manifestacao.eq.ciencia");
    if (modoConf === "entrada") q = q.eq("entrada", "lancada");
    else q = q.neq("entrada", "ignorada"); // nota marcada como sem entrada: a decisão fica com o fiscal
    const { data } = await q.order("id").limit(AUTO_POR_EXECUCAO);
    await rodar(data ?? [], "210200", "confirmação", "confirmacao");
  }
  if (ciencia) {
    const { data } = await admin.from("fiscal_notas").select(campos).eq("tipo", "nfe").eq("situacao", "autorizada").is("manifestacao", null)
      .order("id").limit(AUTO_POR_EXECUCAO);
    await rodar(data ?? [], "210210", "ciência", "ciencia");
  }
  // com manifestação, mas ainda sem o XML (a SEFAZ às vezes demora alguns minutos para liberar)
  const { data: semXml } = await admin.from("fiscal_notas").select(campos).eq("tipo", "nfe").eq("situacao", "autorizada").eq("tem_xml", false)
    .in("manifestacao", ["ciencia", "confirmada"]).lt("manifestacao_em", new Date(Date.now() - 5 * 60_000).toISOString()).order("id").limit(AUTO_POR_EXECUCAO);
  for (const n of semXml ?? []) {
    if (!tempoOk()) break;
    try { const x = await baixarXml(admin, n.id); if (x.ok) r.xml++; } catch (e) { r.erros.push({ id: n.id, numero: n.numero, etapa: "XML", mensagem: msgErro(e) }); }
  }
  return r;
}

// ------------------------------------------------------------------------------------------------
// XML completo pela chave (consChNFe).
async function baixarXml(admin: SupabaseClient, id: number) {
  const { data: nota } = await admin.from("fiscal_notas").select("id, tipo, chave, cnpj_interessado, tem_xml").eq("id", id).maybeSingle();
  if (!nota) throw new ErroUsuario("Nota não encontrada.");
  if (nota.tem_xml) return { ok: true, mensagem: "A nota já tem o XML completo." };
  if (nota.tipo !== "nfe") throw new ErroUsuario("Busca pela chave só para NF-e: o XML do CT-e e da NFS-e chega completo na distribuição.");
  return await baixarXmlCom(admin, await credencialDe(admin, nota.cnpj_interessado), nota.chave, nota.cnpj_interessado);
}

async function baixarXmlCom(admin: SupabaseClient, c: CredEmpresa, chave: string, cnpjInteressado: string) {
  const lote = await consultarChaveNFe(c.cred, c.uf, cnpjInteressado, chave);
  if (lote.erro && !lote.docs.length) {
    const dica = lote.status === "632" || lote.status === "640" || /manifesta|ci[eê]ncia/i.test(lote.mensagem)
      ? " A SEFAZ libera o XML alguns minutos depois da ciência: tente de novo mais tarde." : "";
    return { ok: false, mensagem: `SEFAZ ${lote.status}: ${lote.mensagem}.${dica}` };
  }
  // NSU de quem veio pela chave: o da distribuição, quando vier; senão um número negativo único
  lote.docs.forEach((d, i) => { if (!(d.nsu > 0)) d.nsu = -(Date.now() * 10 + i); });
  const novos = await gravarDocumentos(admin, "nfe", cnpjInteressado, lote, null);
  const completo = lote.docs.some((d) => /^(procnfe|nfeproc)/i.test(d.schema));
  return { ok: completo, novos, mensagem: completo ? "XML completo recebido." : "A SEFAZ ainda não liberou o XML completo: tente de novo em alguns minutos." };
}

// ------------------------------------------------------------------------------------------------
// Consulta o Ambiente Nacional para todas as empresas com certificado (ou só uma) e grava os documentos.
type ResultadoConsulta = { cnpj: string; tipo: Tipo; novos: number; status: string; mensagem: string; erro: boolean; adiado?: boolean };

async function buscarTudo(admin: SupabaseClient, soCnpj: string | null): Promise<ResultadoConsulta[]> {
  const inicio = Date.now();
  let q = admin.from("fiscal_certificados").select("cnpj, uf, tipos, validade").eq("ativo", true);
  if (soCnpj) q = q.eq("cnpj", soCnpj);
  const { data: certs, error } = await q;
  if (error) throw error;
  if (!certs?.length) throw new ErroUsuario(soCnpj ? "Esta empresa não tem certificado cadastrado." : "Nenhuma empresa tem certificado cadastrado (Fiscal › Certificados).");

  const { data: cfg } = await admin.from("fiscal_config").select("data_inicio").eq("id", true).maybeSingle();
  const dataInicio: string | null = cfg?.data_inicio ?? null;
  const resultados: ResultadoConsulta[] = [];
  const orcamento = { documentos: 0 };
  // Cada empresa/tipo recebe uma parte do limite de documentos e do tempo desta execução (senão a fila longa de um
  // tipo — ex.: NF-e na primeira leitura — consome tudo e CT-e/NFS-e nunca são consultados). Vão primeiro os que têm
  // menos a ler (sem leitura ainda conta como pouco); o que sobra de um passa para os seguintes.
  type Trabalho = { c: any; cred: Credencial; uf: string; tipo: Tipo; pendente: number };
  const trabalhos: Trabalho[] = [];
  const { data: ctls } = await admin.from("fiscal_dfe_controle").select("cnpj, tipo, ult_nsu, max_nsu");
  const pendenteDe = (cnpj: string, tipo: string) => {
    const k = (ctls ?? []).find((x) => x.cnpj === cnpj && x.tipo === tipo);
    return k && k.max_nsu != null ? Math.max(0, Number(k.max_nsu) - Number(k.ult_nsu ?? 0)) : 0;
  };
  for (const c of certs) {
    const { data: cr, error: crErr } = await admin.rpc("fiscal_ler_credencial", { p_cnpj: c.cnpj }).single();
    // deno-lint-ignore no-explicit-any
    const credBanco = cr as any;
    let cred: Credencial | null = null;
    let erroCred = "";
    if (crErr || !credBanco?.pfx_base64) erroCred = "Certificado não encontrado no Vault.";
    else {
      try { cred = abrirPfx(credBanco.pfx_base64, credBanco.senha ?? ""); } catch (e) { erroCred = msgErro(e); }
      if (cred && cred.validade.getTime() < Date.now()) erroCred = `Certificado vencido em ${cred.validade.toLocaleDateString("pt-BR")}.`;
    }
    for (const tipo of TIPOS) {
      if (!(c.tipos ?? TIPOS).includes(tipo)) continue;
      if (!cred) {
        resultados.push({ cnpj: c.cnpj, tipo, novos: 0, status: "certificado", mensagem: erroCred, erro: true });
        await gravarControle(admin, c.cnpj, tipo, { ultimo_status: "certificado", ultima_mensagem: erroCred, ultima_consulta: new Date().toISOString() });
        continue;
      }
      trabalhos.push({ c, cred, uf: credBanco.uf ?? c.uf ?? "15", tipo, pendente: pendenteDe(c.cnpj, tipo) });
    }
  }
  trabalhos.sort((a, b) => a.pendente - b.pendente);
  for (let i = 0; i < trabalhos.length; i++) {
    const t = trabalhos[i], restantes = trabalhos.length - i;
    const docsLivres = DOCUMENTOS_POR_EXECUCAO - orcamento.documentos, tempoLivre = TEMPO_MAXIMO_MS - (Date.now() - inicio);
    if (tempoLivre <= 0 || docsLivres <= 0) {
      resultados.push({ cnpj: t.c.cnpj, tipo: t.tipo, novos: 0, status: "limite", mensagem: "Fica para a próxima execução (limite de documentos por execução).", erro: false, adiado: true });
      continue;
    }
    const parte = { documentos: Math.ceil(docsLivres / restantes), prazo: Date.now() + Math.ceil(tempoLivre / restantes) };
    const r = await consultarEmpresa(admin, t.cred, t.c.cnpj, t.uf, t.tipo, inicio, orcamento, dataInicio, parte);
    if (!r.erro && r.status === "138" && t.pendente > 0) r.mensagem += " · a leitura continua na próxima busca.";
    resultados.push(r);
  }
  // mostra na ordem de sempre (empresa, NF-e, CT-e, NFS-e)
  return resultados.sort((a, b) => a.cnpj.localeCompare(b.cnpj) || TIPOS.indexOf(a.tipo) - TIPOS.indexOf(b.tipo));
}

async function gravarControle(admin: SupabaseClient, cnpj: string, tipo: Tipo, campos: Record<string, unknown>) {
  const { error } = await admin.from("fiscal_dfe_controle").upsert({ cnpj, tipo, ...campos }, { onConflict: "cnpj,tipo" });
  if (error) console.error("fiscal_dfe_controle", error);
}

async function consultarEmpresa(admin: SupabaseClient, cred: Credencial, cnpj: string, uf: string, tipo: Tipo, inicio: number, orcamento: { documentos: number }, dataInicio: string | null,
  parte: { documentos: number; prazo: number } = { documentos: DOCUMENTOS_POR_EXECUCAO, prazo: inicio + TEMPO_MAXIMO_MS }): Promise<ResultadoConsulta> {
  let lidos = 0;
  const { data: ctl } = await admin.from("fiscal_dfe_controle").select("*").eq("cnpj", cnpj).eq("tipo", tipo).maybeSingle();
  // A SEFAZ bloqueia (erro 656) quem consulta de novo antes de 1 hora depois de chegar ao fim — vale também para o botão.
  if (ctl?.proxima_consulta && new Date(ctl.proxima_consulta).getTime() > Date.now()) {
    const hora = new Date(ctl.proxima_consulta).toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit", timeZone: "America/Belem" });
    return { cnpj, tipo, novos: 0, status: ctl.ultimo_status ?? "", mensagem: `Sem documentos novos na última consulta; próxima consulta liberada às ${hora}.`, erro: false, adiado: true };
  }
  let ult = Number(ctl?.ult_nsu ?? 0);
  let novos = 0;
  let lote: Lote | null = null;
  try {
    // NFS-e: o ADN entrega desde a primeira nota da empresa; pula o que é anterior à data de início
    if (tipo === "nfse" && dataInicio) {
      const pular = await inicioAdn(cred, cnpj, ult, dataInicio);
      if (pular !== null) {
        ult = pular;
        await gravarControle(admin, cnpj, tipo, { ult_nsu: ult });
      }
    }
    for (let i = 0; i < LOTES_POR_CONSULTA; i++) {
      lote = tipo === "nfse" ? await consultarAdn(cred, cnpj, ult) : await consultarSefaz(tipo, cred, uf, cnpj, ult);
      novos += await gravarDocumentos(admin, tipo, cnpj, lote, dataInicio);
      orcamento.documentos += lote.docs.length;
      lidos += lote.docs.length;
      ult = lote.ultNsu;
      await gravarControle(admin, cnpj, tipo, {
        ult_nsu: ult, max_nsu: lote.maxNsu, ultima_consulta: new Date().toISOString(),
        ultimo_status: lote.status, ultima_mensagem: lote.mensagem,
        proxima_consulta: lote.fim ? new Date(Date.now() + lote.esperarMinutos * 60_000).toISOString() : null,
      });
      if (lote.fim || Date.now() - inicio > TEMPO_MAXIMO_MS || orcamento.documentos >= DOCUMENTOS_POR_EXECUCAO
          || lidos >= parte.documentos || Date.now() > parte.prazo) break;
    }
  } catch (e) {
    const mensagem = "Falha na conexão: " + msgErro(e);
    console.error("consulta", tipo, cnpj, e);
    await gravarControle(admin, cnpj, tipo, {
      ult_nsu: ult, ultima_consulta: new Date().toISOString(), ultimo_status: "conexao", ultima_mensagem: mensagem,
      proxima_consulta: new Date(Date.now() + 15 * 60_000).toISOString(),
    });
    return { cnpj, tipo, novos, status: "conexao", mensagem, erro: true };
  }
  return { cnpj, tipo, novos, status: lote?.status ?? "", mensagem: lote?.mensagem ?? "", erro: !!lote?.erro };
}

// Grava os documentos do lote (o gatilho do banco consolida em fiscal_notas). Documentos emitidos antes da data
// de início não são guardados (eventos, sem data de emissão, sempre são).
async function gravarDocumentos(admin: SupabaseClient, tipo: Tipo, cnpj: string, lote: Lote, dataInicio: string | null): Promise<number> {
  if (!lote.docs.length) return 0;
  const todas = lote.docs.map((d) => {
    let info: Documento;
    try {
      info = tipo === "nfe" ? interpretarNFe(d.schema, d.xml)
        : tipo === "cte" ? interpretarCTe(d.schema, d.xml)
        : interpretarNFSe(d.tipoDocumento ?? d.schema, d.xml);
    } catch (e) {
      console.error("leitura", tipo, d.nsu, e);
      info = { categoria: "outro", chave: d.chave ?? null, numero: null, serie: null, emitente: null, cnpjEmitente: null, destinatario: null, cnpjDestinatario: null, valor: null, dataEmissao: null, evento: null, dados: { erroLeitura: msgErro(e) } };
    }
    return {
      tipo, cnpj_interessado: cnpj, nsu: d.nsu, schema: d.schema, categoria: info.categoria,
      chave: info.chave ?? (d.chave ? d.chave.replace(/\D/g, "") : null), numero: info.numero, serie: info.serie,
      emitente: info.emitente, cnpj_emitente: info.cnpjEmitente, destinatario: info.destinatario,
      cnpj_destinatario: info.cnpjDestinatario, valor: info.valor, data_emissao: info.dataEmissao,
      evento: info.evento, dados: info.dados, xml: d.xml,
    };
  });
  const linhas = dataInicio ? todas.filter((l) => !l.data_emissao || l.data_emissao >= dataInicio) : todas;
  if (!linhas.length) return 0;
  const { data, error } = await admin.from("fiscal_dfe_documentos")
    .upsert(linhas, { onConflict: "tipo,cnpj_interessado,nsu", ignoreDuplicates: true }).select("id");
  if (error) throw error;
  return data?.length ?? 0;
}

// ------------------------------------------------------------------------------------------------
// API da CBS
async function credCbsDe(admin: SupabaseClient, cnpjBase: string): Promise<CredCbs> {
  const { data, error } = await admin.rpc("fiscal_cbs_ler_credencial", { p_cnpj_base: cnpjBase }).maybeSingle();
  // deno-lint-ignore no-explicit-any
  const c = data as any;
  if (error || !c?.client_secret) throw new ErroUsuario(`Sem credencial da API da CBS para o CNPJ base ${cnpjBase} (Fiscal › Certificados e busca).`);
  return { clientId: c.client_id, clientSecret: c.client_secret, ambiente: c.ambiente === "restrita" ? "restrita" : "producao" };
}

// Início do dia em Belém (a cota da Receita volta à meia-noite)
function inicioDoDia(): string {
  const agora = new Date(Date.now() - 3 * 3600_000);
  return new Date(Date.UTC(agora.getUTCFullYear(), agora.getUTCMonth(), agora.getUTCDate(), 3)).toISOString();
}

async function solicitarCbs(admin: SupabaseClient, cnpjBase: string, api: "creditos" | "debitos", nome: string) {
  if (!/^\d{8}$/.test(cnpjBase)) throw new ErroUsuario("CNPJ inválido.");
  const cred = await credCbsDe(admin, cnpjBase);
  const { count } = await admin.from("fiscal_cbs_solicitacoes").select("id", { count: "exact", head: true })
    .eq("cnpj_base", cnpjBase).eq("api", api).not("tiquete", "is", null).gte("solicitado_em", inicioDoDia());
  if ((count ?? 0) >= 4) return { api, ok: false, mensagem: "As 4 solicitações de hoje desta consulta já foram usadas: a cota da Receita volta à meia-noite." };
  const { data: andamento } = await admin.from("fiscal_cbs_solicitacoes").select("id").eq("cnpj_base", cnpjBase).eq("api", api)
    .in("situacao", ["PENDENTE", "EM_PROCESSAMENTO", "CONCLUIDA"]).not("tiquete", "is", null).limit(1);
  if (andamento?.length) return { api, ok: false, mensagem: "Já há uma solicitação desta consulta em andamento: aguarde a Receita processar (ou clique em “Conferir andamento”)." };

  const webhook = `${SUPABASE_URL}/functions/v1/fiscal-dfe?cbs_webhook=1`;
  let r;
  try {
    r = await abrirSolicitacao(cred, api, cnpjBase, webhook);
  } catch (e) {
    // se a Receita não alcançar o endereço do aviso, segue sem aviso (a conferência fica pelo agendamento/botão)
    if (e instanceof ErroCbs && e.status === 400 && /url|retorno|webhook/i.test(e.message)) {
      try { r = await abrirSolicitacao(cred, api, cnpjBase, ""); } catch (e2) { return { api, ok: false, mensagem: msgErro(e2) }; }
    } else return { api, ok: false, mensagem: msgErro(e) };
  }
  const { data: s, error } = await admin.from("fiscal_cbs_solicitacoes").insert({
    cnpj_base: cnpjBase, api, tiquete: r.tiquete, situacao: "PENDENTE", tea_segundos: r.teaSegundos, solicitado_por: nome,
  }).select("id").single();
  if (error) throw error;
  return { api, ok: true, id: s.id, teaSegundos: r.teaSegundos, mensagem: "Solicitação aceita pela Receita." };
}

// deno-lint-ignore no-explicit-any
async function processarSolicitacao(admin: SupabaseClient, s: any): Promise<{ id: number; situacao: string; registros?: number; mensagem?: string }> {
  if (!s.tiquete || ["IMPORTADA", "ERRO", "EXPIRADA"].includes(s.situacao)) return { id: s.id, situacao: s.situacao };
  const atualizar = (campos: Record<string, unknown>) =>
    admin.from("fiscal_cbs_solicitacoes").update({ ...campos, atualizado_em: new Date().toISOString() }).eq("id", s.id);
  try {
    const cred = await credCbsDe(admin, s.cnpj_base);
    const st = await situacaoSolicitacao(cred, s.tiquete);
    if (st.situacao === "ERRO" || st.situacao === "EXPIRADA") {
      await atualizar({ situacao: st.situacao, codigo_erro: st.codigoErro, mensagem_erro: st.mensagemErro });
      return { id: s.id, situacao: st.situacao, mensagem: st.mensagemErro ?? "" };
    }
    if (st.situacao !== "CONCLUIDA") {
      await atualizar({ situacao: st.situacao });
      return { id: s.id, situacao: st.situacao };
    }
    const arquivo = await baixarRetorno(cred, s.tiquete);
    if (!arquivo) { await atualizar({ situacao: "CONCLUIDA" }); return { id: s.id, situacao: "CONCLUIDA", mensagem: "Arquivo ainda indisponível." }; }
    const { data: n, error } = await admin.rpc("fiscal_cbs_importar", { p_solicitacao_id: s.id, p_arquivo: arquivo });
    if (error) throw error;
    return { id: s.id, situacao: "IMPORTADA", registros: Number(n) || 0 };
  } catch (e) {
    console.error("cbs processar", s.id, msgErro(e));
    await atualizar({ mensagem_erro: msgErro(e) });
    return { id: s.id, situacao: s.situacao, mensagem: msgErro(e) };
  }
}

async function processarPendentes(admin: SupabaseClient) {
  const { data } = await admin.from("fiscal_cbs_solicitacoes").select("*")
    .in("situacao", ["PENDENTE", "EM_PROCESSAMENTO", "CONCLUIDA"]).not("tiquete", "is", null).order("id").limit(20);
  const resultados = [];
  for (const s of data ?? []) resultados.push(await processarSolicitacao(admin, s));
  return { resultados };
}
