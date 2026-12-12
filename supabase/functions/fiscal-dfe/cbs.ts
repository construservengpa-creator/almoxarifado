// API de Apuração Assistida da CBS (Receita Federal, v2) — docs.receitafederal.gov.br/apuracao-cbs
//   token:     POST https://api.receitafederal.gov.br/token (OAuth2 client credentials, Basic client_id:client_secret)
//   abrir:     POST {base}/creditos/{cnpj base} (ou /debitos)  { urlRetorno }  → 201 { tiqueteSolicitacao, tEASegundos }
//   situação:  GET  {base}/situacao/{tíquete}  → { situacao: PENDENTE | EM_PROCESSAMENTO | CONCLUIDA | ERRO | EXPIRADA }
//   download:  GET  {base}/download/{tíquete}  → { urlAssinada, urlAssinadaExpiraEm }; o arquivo (JSON) é baixado com GET
//              direto na urlAssinada, sem token. A urlAssinada é um segredo temporário: não vai para log nem para o banco.
// Base: produção /apuracao-cbs/v2, produção restrita /prr-apuracao-cbs/v2. Até 4 solicitações por dia por credencial e API.

const RAIZ = "https://api.receitafederal.gov.br";
export type AmbienteCbs = "producao" | "restrita";
export type CredCbs = { clientId: string; clientSecret: string; ambiente: AmbienteCbs };

const base = (a: AmbienteCbs) => `${RAIZ}/${a === "restrita" ? "prr-apuracao-cbs" : "apuracao-cbs"}/v2`;

export class ErroCbs extends Error {
  constructor(public status: number, public codigo: string, mensagem: string) { super(mensagem); }
}

async function lerJson(r: Response): Promise<Record<string, unknown>> {
  const t = await r.text();
  try { return t ? JSON.parse(t) : {}; } catch { return { mensagemErro: t.slice(0, 300) }; }
}

function erroDe(status: number, j: Record<string, unknown>, contexto: string): ErroCbs {
  const codigo = String(j.codigoErro ?? j.error ?? "HTTP_" + status);
  const msg = String(j.mensagemErro ?? j.error_description ?? j.message ?? "");
  const dica = status === 429 ? " (limite de 4 solicitações por dia já usado — a cota volta à meia-noite)"
    : status === 401 ? " (confira a credencial: client_id, client_secret e se ela é do CNPJ da matriz)" : "";
  return new ErroCbs(status, codigo, `${contexto}: ${codigo}${msg ? " — " + msg : ""}${dica}`);
}

// Token em cache por credencial (vale 1 hora; renova 5 minutos antes)
const tokens = new Map<string, { token: string; expira: number }>();

export async function tokenCbs(c: CredCbs): Promise<string> {
  const k = c.clientId + "|" + c.ambiente;
  const t = tokens.get(k);
  if (t && t.expira > Date.now() + 300_000) return t.token;
  const r = await fetch(`${RAIZ}/token`, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded", Authorization: "Basic " + btoa(`${c.clientId}:${c.clientSecret}`) },
    body: new URLSearchParams({ grant_type: "client_credentials" }).toString(),
  });
  const j = await lerJson(r);
  if (!r.ok || !j.access_token) throw erroDe(r.status, j, "Token da Receita");
  const seg = Number(j.expires_in) || 3600;
  tokens.set(k, { token: String(j.access_token), expira: Date.now() + seg * 1000 });
  return String(j.access_token);
}

export async function abrirSolicitacao(c: CredCbs, api: "creditos" | "debitos", cnpjBase: string, urlRetorno: string) {
  const token = await tokenCbs(c);
  const r = await fetch(`${base(c.ambiente)}/${api}/${cnpjBase}`, {
    method: "POST",
    headers: { "Content-Type": "application/json", Authorization: "Bearer " + token },
    body: JSON.stringify({ urlRetorno }),
  });
  const j = await lerJson(r);
  if (r.status !== 201 && !(r.ok && j.tiqueteSolicitacao)) throw erroDe(r.status, j, "Solicitação à Receita");
  return { tiquete: String(j.tiqueteSolicitacao), teaSegundos: j.tEASegundos == null ? null : Number(j.tEASegundos) };
}

export async function situacaoSolicitacao(c: CredCbs, tiquete: string) {
  const token = await tokenCbs(c);
  const r = await fetch(`${base(c.ambiente)}/situacao/${encodeURIComponent(tiquete)}`, {
    headers: { Accept: "application/json", Authorization: "Bearer " + token },
  });
  const j = await lerJson(r);
  if (!r.ok && !j.situacao) throw erroDe(r.status, j, "Situação da solicitação");
  return { situacao: String(j.situacao ?? "ERRO"), codigoErro: j.codigoErro ? String(j.codigoErro) : null, mensagemErro: j.mensagemErro ? String(j.mensagemErro) : null };
}

// Baixa o arquivo de retorno (JSON). Devolve null se ainda não estiver disponível (404).
export async function baixarRetorno(c: CredCbs, tiquete: string): Promise<Record<string, unknown> | null> {
  const token = await tokenCbs(c);
  const r = await fetch(`${base(c.ambiente)}/download/${encodeURIComponent(tiquete)}`, {
    headers: { Accept: "application/json", Authorization: "Bearer " + token },
  });
  const j = await lerJson(r);
  if (r.status === 404) return null;
  if (!r.ok || !j.urlAssinada) throw erroDe(r.status, j, "Link de download");
  const arq = await fetch(String(j.urlAssinada)); // sem token e sem cabeçalhos, como pede a documentação
  if (!arq.ok) throw new ErroCbs(arq.status, "DOWNLOAD", `Download do arquivo de retorno: HTTP ${arq.status}`);
  return await arq.json();
}
