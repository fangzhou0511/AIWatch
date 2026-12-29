const vscode = require('vscode');
const fs = require('fs');
const path = require('path');
const os = require('os');

exports.activate = function(context) {
  if (!context.storageUri || context.storageUri.scheme !== 'file') return;
  const workspace = path.dirname(context.storageUri.fsPath);
  const folder = path.join(os.homedir(),'Library','Application Support','AIWatch','Copilot');
  fs.mkdirSync(folder,{recursive:true,mode:0o700});
  const filename = path.basename(workspace)+'.request';
  const request = path.join(folder,filename);
  let busy = false;
  async function openChat() {
    if (busy || !fs.existsSync(request)) return;
    busy = true;
    let id;
    try {
      if (Math.abs(Date.now()-fs.statSync(request).mtimeMs)>30000) return;
      id = fs.readFileSync(request,'utf8');
      if (!/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(id)) return;
      fs.unlinkSync(request);
      const ack = state => fs.writeFileSync(path.join(folder,id+'.result'),state,{mode:0o600});
      if (!['.json','.jsonl'].some(ext=>fs.existsSync(path.join(workspace,'chatSessions',id+ext)))) return ack('missing');
      const resource = vscode.Uri.parse('vscode-chat-session://local/'+Buffer.from(id).toString('base64url'));
      try {
        await vscode.commands.executeCommand('workbench.action.chat.openSessionInSidebar',
          {session:{provider:{chatSessionType:'local'},resource}});
        ack('opened');
      } catch { ack('failed'); }
    } catch { /* Request cleared by the client. */ }
    finally { busy = false; }
  }
  const watcher = fs.watch(folder,(_,file)=>{ if (file===filename) openChat(); });
  context.subscriptions.push({dispose(){watcher.close();}});
  openChat();
};
