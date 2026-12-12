/** Wallet notification service only. Legacy messenger DO classes are retained
 * solely to preserve existing storage and migration history. No public route
 * can invoke them. Do not delete bindings or deploy before migration sign-off.
 */
import { WalletPushHub, walletPushFetch } from './wallet-push.mjs';
const retired = () => Response.json({error:'legacy_messenger_retired'}, {status:410,headers:{'cache-control':'no-store'}});
// Keep class names/migrations but not legacy runtime, including hibernating sockets.
// Do not access storage: existing history must remain available for operator backup.
class RetiredMessengerObject {
  async fetch() { return retired(); }
  async alarm() { /* Do not purge legacy history before migration. */ }
  async webSocketMessage(ws) { try { ws.close(1008,'Legacy messenger retired'); } catch {} }
  async webSocketClose() {}
  async webSocketError(ws) { try { ws.close(1011,'Legacy messenger retired'); } catch {} }
}
class SpyderMessageRoom extends RetiredMessengerObject {}
class ChatHub extends RetiredMessengerObject {}
export { SpyderMessageRoom, ChatHub };
export { WalletPushHub };

export default {
  async fetch(request, env) {
    const { pathname } = new URL(request.url);
    if (pathname.startsWith('/wallet-push/v1/')) return walletPushFetch(request, env);
    if (pathname === '/health' && request.method === 'GET') {
      return Response.json({status:'ok',service:'spyder-wallet-push',messenger:'retired'}, {headers:{'cache-control':'no-store'}});
    }
    return retired();
  }
};
