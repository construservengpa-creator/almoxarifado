// CAPTCHA (Cloudflare Turnstile) das telas de login, cadastro e recuperação de senha.
//
// Para ligar: 1) cole abaixo a "Site Key" do Turnstile (é pública; a Secret Key vai SÓ no painel do Supabase);
//             2) publique e espere os aparelhos atualizarem;
//             3) só então ligue o CAPTCHA no Supabase (Authentication > Bot and Abuse Protection).
// Com a chave vazia nada muda. O projeto do Supabase é compartilhado: ao ligar lá, TODOS os apps que fazem login nele
// (Painel de Suprimentos, Medições, Controle de Notas) precisam enviar o captchaToken, senão param de entrar.
(function(){
  'use strict';
  const CAPTCHA_SITE_KEY='';
  const API='https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit';
  const ESPERA_MS=30000;
  let carregando=null, ocupado=false;

  function carregar(){
    if(window.turnstile)return Promise.resolve();
    if(!carregando)carregando=new Promise((ok,falha)=>{
      const s=document.createElement('script'); s.src=API; s.async=true;
      const t=setTimeout(()=>erro(),ESPERA_MS);
      function erro(){ clearTimeout(t); carregando=null; s.remove(); falha(new Error('Não foi possível carregar a verificação de segurança. Confira a internet e tente de novo.')); }
      s.onload=()=>{ if(!window.turnstile)return erro(); clearTimeout(t); ok(); };
      s.onerror=erro; document.head.appendChild(s);
    });
    return carregando;
  }

  // Devolve um token novo (cada um vale uma única tentativa) ou undefined se o CAPTCHA não estiver configurado.
  // A janela só aparece quando a Cloudflare pede uma confirmação da pessoa.
  window.captchaLogin=async function(){
    if(!CAPTCHA_SITE_KEY)return undefined;
    if(ocupado)throw new Error('Aguarde a verificação de segurança terminar.');
    ocupado=true;
    let fundo,id,tempo;
    try{
      await carregar();
      return await new Promise((ok,falha)=>{
        fundo=document.createElement('div');
        fundo.style.cssText='position:fixed;inset:0;z-index:2147483000;display:flex;flex-direction:column;gap:14px;align-items:center;justify-content:center;background:rgba(0,0,0,.6);visibility:hidden';
        const caixa=document.createElement('div');
        const cancelar=document.createElement('button'); cancelar.type='button'; cancelar.textContent='Cancelar';
        cancelar.style.cssText='padding:10px 18px;border:0;border-radius:8px;background:#fff;color:#222;font:600 14px system-ui;cursor:pointer';
        cancelar.onclick=()=>falha(new Error('Verificação de segurança cancelada.'));
        fundo.append(caixa,cancelar); document.body.appendChild(fundo);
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
      ocupado=false; clearTimeout(tempo);
      if(id!==undefined)try{ window.turnstile.remove(id); }catch(e){}
      if(fundo)fundo.remove();
    }
  };
})();
