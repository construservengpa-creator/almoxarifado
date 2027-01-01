// CAPTCHA (Cloudflare Turnstile) de todos os apps do Capivara que entram no projeto "Estoque" do Supabase.
//
// Arquivo ÚNICO: os outros repositórios carregam este mesmo endereço (.../almoxarifado/captcha.js), então a chave fica só aqui.
//   almoxarifado: index.html, aprovacoes/, contagem/, notificacoes/
//   Painel-suprimentos: index.html, medicoes/ · ControleNotasFiscais: index.html, validador/ · Medi-oAlimenta-o: index.html
// A tag deve vir ANTES da biometria (capivara-biometria), que guarda o fetch da página e entra com a senha por conta própria.
//
// Como funciona: todo pedido de login com senha, cadastro ou recuperação recebe o token do Turnstile antes de sair.
// Renovação de sessão não passa por aqui: quem já está logado não percebe nada.
//
// Para ligar: 1) cole abaixo a "Site Key" do Turnstile (é pública; a Secret Key vai SÓ no painel do Supabase);
//             2) publique TODOS os apps e espere os aparelhos atualizarem;
//             3) só então ligue o CAPTCHA no Supabase (Authentication > Bot and Abuse Protection).
// Com a chave vazia nada muda.
(function(){
  'use strict';
  const CAPTCHA_SITE_KEY='';
  const PROJETO='https://qjmqburjyqlgwjihvlgp.supabase.co';
  const API='https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit';
  const ESPERA_MS=30000, FRENTE=2147483647;
  if(!CAPTCHA_SITE_KEY||!window.fetch||window.__capivaraCaptcha)return;
  window.__capivaraCaptcha=true;

  const fetchOrig=window.fetch;
  let carregando=null, fila=Promise.resolve();

  function carregar(){
    if(window.turnstile)return Promise.resolve();
    if(!carregando)carregando=new Promise((ok,falha)=>{
      const s=document.createElement('script'); s.src=API; s.async=true;
      const erro=()=>{ clearTimeout(t); carregando=null; s.remove(); falha(new Error('Não foi possível carregar a verificação de segurança. Confira a internet e tente de novo.')); };
      const t=setTimeout(erro,ESPERA_MS);
      s.onload=()=>{ if(!window.turnstile)return erro(); clearTimeout(t); ok(); };
      s.onerror=erro; document.head.appendChild(s);
    });
    return carregando;
  }

  // Um token novo a cada chamada (cada um vale uma única tentativa).
  // A janela só aparece quando a Cloudflare pede uma confirmação da pessoa.
  async function pegarToken(){
    await carregar();
    let fundo,id,tempo;
    try{
      return await new Promise((ok,falha)=>{
        fundo=document.createElement('div');
        fundo.style.cssText='position:fixed;inset:0;z-index:'+FRENTE+';display:flex;flex-direction:column;gap:14px;align-items:center;justify-content:center;background:rgba(0,0,0,.6);visibility:hidden';
        const caixa=document.createElement('div');
        const cancelar=document.createElement('button'); cancelar.type='button'; cancelar.textContent='Cancelar';
        cancelar.style.cssText='padding:10px 18px;border:0;border-radius:8px;background:#fff;color:#222;font:600 14px system-ui;cursor:pointer';
        cancelar.onclick=()=>falha(new Error('Verificação de segurança cancelada.'));
        fundo.append(caixa,cancelar); document.documentElement.appendChild(fundo); // por último: fica acima da tela da biometria
        const erro=()=>falha(new Error('A verificação de segurança falhou. Tente de novo.'));
        tempo=setTimeout(erro,ESPERA_MS);
        id=window.turnstile.render(caixa,{
          sitekey:CAPTCHA_SITE_KEY, language:'pt-br', appearance:'interaction-only',
          callback:ok,
          'error-callback':()=>{ erro(); return true; },
          'timeout-callback':erro,
          'unsupported-callback':()=>falha(new Error('Este navegador não aceita a verificação de segurança. Atualize-o ou use outro.')),
          'before-interactive-callback':()=>{ clearTimeout(tempo); fundo.style.visibility='visible'; },
        });
      });
    } finally {
      clearTimeout(tempo);
      if(id!==undefined)try{ window.turnstile.remove(id); }catch(e){}
      if(fundo)fundo.remove();
    }
  }

  // Aviso próprio: algumas telas trocam qualquer erro por "e-mail ou senha inválidos".
  function avisar(texto){
    const a=document.createElement('div'); a.setAttribute('role','alert'); a.textContent=texto;
    a.style.cssText='position:fixed;left:50%;top:16px;transform:translateX(-50%);z-index:'+FRENTE+';max-width:calc(100% - 32px);padding:12px 16px;border-radius:8px;background:#b03030;color:#fff;font:600 14px/1.4 system-ui;box-shadow:0 8px 24px rgba(0,0,0,.4)';
    document.documentElement.appendChild(a); setTimeout(()=>a.remove(),8000);
  }
  // 403 de propósito: com 400/401 a biometria entenderia "senha errada" e apagaria a senha guardada no aparelho.
  function recusa(texto){
    avisar(texto);
    return new Response(JSON.stringify({code:403,error_code:'captcha_failed',msg:texto,message:texto}),{status:403,headers:{'Content-Type':'application/json'}});
  }

  function precisa(url){
    if(!url.startsWith(PROJETO+'/auth/v1/'))return false;
    const u=new URL(url), rota=u.pathname.slice('/auth/v1/'.length);
    return rota==='token'?u.searchParams.get('grant_type')==='password':['signup','recover','otp','magiclink','resend'].includes(rota);
  }

  window.fetch=async function(entrada,init){
    const url=typeof entrada==='string'?entrada:(entrada&&entrada.url)||String(entrada);
    if(!init||typeof init.body!=='string'||!precisa(url))return fetchOrig.apply(window,arguments);
    let corpo; try{ corpo=JSON.parse(init.body); }catch(e){ return fetchOrig.apply(window,arguments); }
    const vez=fila.then(pegarToken); fila=vez.catch(()=>{}); // uma verificação por vez
    let token; try{ token=await vez; }catch(e){ return recusa(e.message); }
    corpo.gotrue_meta_security={...corpo.gotrue_meta_security,captcha_token:token};
    const r=await fetchOrig.call(window,entrada,{...init,body:JSON.stringify(corpo)});
    if(!r.ok){ const d=await r.clone().json().catch(()=>null);
      if(d&&(d.error_code==='captcha_failed'||d.code==='captcha_failed'))return recusa('A verificação de segurança não foi aceita. Tente de novo.'); }
    return r;
  };
})();
