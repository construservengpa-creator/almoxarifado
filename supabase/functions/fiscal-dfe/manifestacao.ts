// Manifestação do destinatário da NF-e (NT 2012.002 e posteriores): evento assinado com o certificado A1
// da empresa destinatária e enviado à Recepção de Evento do Ambiente Nacional (cOrgao 91).
//   210210 Ciência da operação      — libera o download do XML completo
//   210200 Confirmação da operação  — a operação aconteceu (mercadoria recebida)
//   210220 Desconhecimento da operação
//   210240 Operação não realizada   — exige justificativa (15 a 255 caracteres)
//
// Assinatura XMLDSig (RSA-SHA1, C14N 1.0, enveloped) como pede o leiaute da NF-e. O XML é montado já na forma
// canônica (sem espaços, atributos em ordem, elementos vazios abertos e fechados), então a forma canônica de
// infEvento é o próprio texto com a declaração do namespace da NF-e herdada do elemento pai.
import forge from "npm:node-forge@1.3.1";
import type { Credencial } from "./certificado.ts";
import { achar, lerXml } from "./leitura.ts";

export const EVENTOS: Record<string, string> = {
  "210210": "Ciencia da Operacao",
  "210200": "Confirmacao da Operacao",
  "210220": "Desconhecimento da Operacao",
  "210240": "Operacao nao Realizada",
};

const NS_NFE = "http://www.portalfiscal.inf.br/nfe";
const NS_DSIG = "http://www.w3.org/2000/09/xmldsig#";
const C14N = "http://www.w3.org/TR/2001/REC-xml-c14n-20010315";

// Texto de elemento na forma canônica.
const escTexto = (s: string) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");

// Data e hora no fuso de Belém (UTC-3), formato AAAA-MM-DDThh:mm:ss-03:00.
export function agoraBrasil(d = new Date()): string {
  const t = new Date(d.getTime() - 3 * 3600_000 - 60_000); // 1 min antes: o relógio da SEFAZ recusa evento "no futuro"
  return t.toISOString().slice(0, 19) + "-03:00";
}

export type EventoMontado = { id: string; xmlEvento: string; envEvento: string };

export function montarEvento(cred: Credencial, p: {
  cnpj: string; chave: string; tpEvento: string; justificativa?: string; nSeq?: number; dhEvento?: string; idLote?: string;
}): EventoMontado {
  const desc = EVENTOS[p.tpEvento];
  if (!desc) throw new Error("Tipo de evento inválido.");
  if (!/^\d{14}$/.test(p.cnpj)) throw new Error("CNPJ inválido.");
  if (!/^\d{44}$/.test(p.chave)) throw new Error("Chave de acesso inválida.");
  const nSeq = p.nSeq ?? 1;
  let just = "";
  if (p.tpEvento === "210240") {
    just = String(p.justificativa ?? "").replace(/[\x00-\x1f\x7f]/g, " ").replace(/\s+/g, " ").trim();
    if (just.length < 15 || just.length > 255) throw new Error("Informe a justificativa (de 15 a 255 caracteres).");
  }
  const id = `ID${p.tpEvento}${p.chave}${String(nSeq).padStart(2, "0")}`;
  const filhos = `<cOrgao>91</cOrgao><tpAmb>1</tpAmb><CNPJ>${p.cnpj}</CNPJ><chNFe>${p.chave}</chNFe>` +
    `<dhEvento>${p.dhEvento ?? agoraBrasil()}</dhEvento><tpEvento>${p.tpEvento}</tpEvento><nSeqEvento>${nSeq}</nSeqEvento>` +
    `<verEvento>1.00</verEvento><detEvento versao="1.00"><descEvento>${desc}</descEvento>` +
    (just ? `<xJust>${escTexto(just)}</xJust>` : "") + `</detEvento>`;
  const infCanonico = `<infEvento xmlns="${NS_NFE}" Id="${id}">${filhos}</infEvento>`;
  const infDoc = `<infEvento Id="${id}">${filhos}</infEvento>`;

  const sha1b64 = (s: string) => {
    const md = forge.md.sha1.create();
    md.update(s, "utf8");
    return forge.util.encode64(md.digest().getBytes());
  };
  const digest = sha1b64(infCanonico);
  const signedInfoCorpo = `<CanonicalizationMethod Algorithm="${C14N}"></CanonicalizationMethod>` +
    `<SignatureMethod Algorithm="${NS_DSIG}rsa-sha1"></SignatureMethod>` +
    `<Reference URI="#${id}"><Transforms><Transform Algorithm="${NS_DSIG}enveloped-signature"></Transform>` +
    `<Transform Algorithm="${C14N}"></Transform></Transforms><DigestMethod Algorithm="${NS_DSIG}sha1"></DigestMethod>` +
    `<DigestValue>${digest}</DigestValue></Reference>`;
  const signedInfoCanonico = `<SignedInfo xmlns="${NS_DSIG}">${signedInfoCorpo}</SignedInfo>`;

  const chave = forge.pki.privateKeyFromPem(cred.keyPem) as forge.pki.rsa.PrivateKey;
  const md = forge.md.sha1.create();
  md.update(signedInfoCanonico, "utf8");
  const assinatura = forge.util.encode64(chave.sign(md));
  const certB64 = (cred.certPem.match(/-----BEGIN CERTIFICATE-----([\s\S]+?)-----END CERTIFICATE-----/) ?? [])[1]?.replace(/\s+/g, "");
  if (!certB64) throw new Error("Certificado sem a parte pública.");

  const signature = `<Signature xmlns="${NS_DSIG}"><SignedInfo>${signedInfoCorpo}</SignedInfo>` +
    `<SignatureValue>${assinatura}</SignatureValue><KeyInfo><X509Data><X509Certificate>${certB64}</X509Certificate></X509Data></KeyInfo></Signature>`;
  const xmlEvento = `<evento xmlns="${NS_NFE}" versao="1.00">${infDoc}${signature}</evento>`;
  const idLote = p.idLote ?? String(Date.now()).slice(-15);
  const envEvento = `<envEvento xmlns="${NS_NFE}" versao="1.00"><idLote>${idLote}</idLote>${xmlEvento}</envEvento>`;
  return { id, xmlEvento, envEvento };
}

export type RetornoEvento = {
  ok: boolean; cStat: string; xMotivo: string; protocolo: string | null; dhRegistro: string | null; xmlRetorno: string; procEvento: string | null;
};

// Lê a resposta da Recepção de Evento. 135/136 = registrado; 573 = já registrado antes (duplicidade) — conta como feito.
export function lerRetornoEvento(resposta: string, xmlEvento: string): RetornoEvento {
  const raiz = lerXml(resposta);
  const ret = achar(raiz, "retEnvEvento");
  if (!ret) {
    const falha = String(achar(raiz, "Text")?.["#text"] ?? achar(raiz, "Text") ?? resposta).slice(0, 300);
    return { ok: false, cStat: "", xMotivo: falha, protocolo: null, dhRegistro: null, xmlRetorno: resposta.slice(0, 20000), procEvento: null };
  }
  const inf = achar(ret, "infEvento");
  const cStat = String(inf?.cStat ?? ret.cStat ?? "");
  const xMotivo = String(inf?.xMotivo ?? ret.xMotivo ?? "");
  const ok = ["135", "136", "573"].includes(cStat);
  const retEvento = (resposta.match(/<retEvento[\s\S]*?<\/retEvento>/) ?? [])[0] ?? null;
  return {
    ok, cStat, xMotivo,
    protocolo: inf?.nProt ? String(inf.nProt) : null,
    dhRegistro: inf?.dhRegEvento ? String(inf.dhRegEvento) : null,
    xmlRetorno: (retEvento ?? resposta).slice(0, 20000),
    procEvento: ok && retEvento ? `<procEventoNFe xmlns="${NS_NFE}" versao="1.00">${xmlEvento}${retEvento}</procEventoNFe>` : null,
  };
}
