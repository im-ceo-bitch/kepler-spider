// APNs delivery: notifications never contain plaintext, wallet keys, or encrypted envelopes.
// The provider authentication key stays in Cloudflare secrets, never in the iOS binary.
const textEncoder = new TextEncoder();
const base64url = bytes => btoa(String.fromCharCode(...bytes))
  .replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/g, '');
const encoded = obj => base64url(textEncoder.encode(JSON.stringify(obj)));

export const apnsConfigured = env => Boolean(
  env?.APNS_TEAM_ID && env?.APNS_KEY_ID && env?.APNS_PRIVATE_KEY && env?.APNS_BUNDLE_ID &&
  /^[A-Z0-9]{10}$/.test(env.APNS_TEAM_ID) && /^[A-Z0-9]{10}$/.test(env.APNS_KEY_ID) &&
  /^[A-Za-z0-9.-]+$/.test(env.APNS_BUNDLE_ID)
);

// Returns the APNs response status; 0 is a delivery transport or configuration failure.
export async function sendAPNs(env, deviceToken, event, fetcher = fetch, tone = 'pulse', walletEvent = null) {
  if (!apnsConfigured(env) || !/^(?:[a-f0-9]{2}){16,128}$/i.test(deviceToken)) return 0;
  if (!['message','invite','test','wallet','wallet_test'].includes(event)) return 0;
  if(event==='wallet' && (!walletEvent || !/^[0-9a-f-]{36}$/.test(walletEvent.id) || !['incoming','outgoing'].includes(walletEvent.direction) || !['confirmed','failed'].includes(walletEvent.state)))return 0;
  try {
    const keyPEM = env.APNS_PRIVATE_KEY.replace(/\\n/g, '\n');
    const raw = keyPEM.replace(/-----BEGIN PRIVATE KEY-----|-----END PRIVATE KEY-----|\s/g, '');
    const keyData = Uint8Array.from(atob(raw), c => c.charCodeAt(0));
    const key = await crypto.subtle.importKey('pkcs8', keyData,
      {name:'ECDSA', namedCurve:'P-256'}, false, ['sign']);
    const now = Math.floor(Date.now() / 1000);
    const head = encoded({alg:'ES256',kid:env.APNS_KEY_ID});
    const body = encoded({iss:env.APNS_TEAM_ID,iat:now});
    const signed = head + '.' + body;
    const signature = new Uint8Array(await crypto.subtle.sign(
      {name:'ECDSA',hash:'SHA-256'},key,textEncoder.encode(signed)));
    // Apple's APNs expects the JOSE / P1363 signature, returned by WebCrypto.
    if(signature.length !== 64)return 0;
    const jwt = signed + '.' + base64url(signature);
    const host = env.APNS_ENVIRONMENT === 'development'
      ? 'api.development.push.apple.com' : 'api.push.apple.com';
    const sound = tone === 'mute' ? undefined : tone === 'system' ? 'default'
      : event === 'invite' ? 'spyder_connect.caf' : event==='wallet'&&walletEvent.state==='confirmed'&&walletEvent.direction==='outgoing' ? 'spyder_sent.caf' : 'spyder_receive.caf';
    const payload = event==='wallet_test' ? {aps:{alert:{title:'Spyder Wallet',body:'Проверка финансовых уведомлений. Это не транзакция.'},...(sound?{sound}:{}),'thread-id':'spyder.wallet'},spyder_event:'wallet_test'} : event==='wallet' ? {aps:{alert:{title:'Spyder Wallet',body:walletEvent.state==='failed'?'Операция не выполнена. Откройте кошелёк.':walletEvent.direction==='incoming'?'Новая входящая операция. Откройте кошелёк.':'Исходящая операция подтверждена. Откройте кошелёк.'},...(sound?{sound}:{}),'thread-id':'spyder.wallet'},spyder_event:'wallet',spyder_wallet_event:walletEvent.id} : {aps:{alert:{title:'Spyder Network',body:event === 'invite'
      ? 'Новый контакт. Можно начать переписку' : event === 'test' ? 'Проверка уведомлений Spyder'
      : 'Новое зашифрованное сообщение'},
      ...(sound ? {sound} : {}), 'thread-id':'spyder.chat'},spyder_event:event};
    const response = await fetcher(`https://${host}/3/device/${deviceToken}`, {
      method:'POST', redirect:'error', signal:AbortSignal.timeout(12000), headers:{authorization:'bearer '+jwt,'apns-topic':env.APNS_BUNDLE_ID,
        'apns-push-type':'alert','apns-priority':'10','content-type':'application/json',...(event==='wallet'?{'apns-collapse-id':walletEvent.id,'apns-expiration':String(now+3600)}:{})},
      body:JSON.stringify(payload)
    });
    return response.status;
  } catch { return 0; }
}
