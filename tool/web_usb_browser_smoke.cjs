
globalThis.self = globalThis;
globalThis.window = globalThis;
globalThis.isSecureContext = true;
globalThis.navigator ??= {};
const deadline = setTimeout(() => { console.error('Mock smoke timed out'); process.exitCode = 1; }, 5000);
globalThis.reportResult = value => { clearTimeout(deadline); console.log(value); if(!value.startsWith('PASS:')) process.exitCode = 1; };
const alternate = {
  alternateSetting: 1, interfaceClass: 7, interfaceSubclass: 1,
  interfaceProtocol: 2, endpoints: [{ endpointNumber: 4, direction:'out', type:'bulk' }]
};
const iface = { interfaceNumber: 5, alternate: { alternateSetting: 0 }, alternates: [alternate] };
const cfg = {configurationValue: 2, interfaces: [iface]};
const device = {
  vendorId:123, productId:456, serialNumber:'serial', productName:'Mock printer',
  opened:false, configuration:null, configurations:[cfg],
  async open(){ this.opened=true; },
  async selectConfiguration(n){ if(n!==2)throw Error('wrong configuration');this.configuration=cfg; },
  async claimInterface(n){ if(n!==5)throw Error('wrong interface'); },
  async selectAlternateInterface(n,a){if(n!==5||a!==1)throw Error('wrong alternate');iface.alternate=alternate;},
  async transferOut(n,b){if(n!==4||!(b instanceof Uint8Array)||b.length!==3||b[0]!==0||b[1]!==13||b[2]!==255)throw Error('wrong bytes');return {status:'ok', bytesWritten:b.length};},
  async releaseInterface(n){if(n!==5)throw Error('wrong release');},
  async close(){this.opened=false;}
};
const listeners = new Set();
let chosen = 0;
const usb = {
  getDevices: async () => [device],
  requestDevice: async ({filters}) => { if(filters.length!==2||filters.some(f=>f.classCode!==7||f.subclassCode!==1||![1,2].includes(f.protocolCode)))throw Error('unsafe filter');if(chosen++)throw new DOMException('cancelled','NotFoundError');return device; },
  addEventListener: (name,fn) => {if(name==='disconnect')listeners.add(fn);},
  removeEventListener: (name,fn) => listeners.delete(fn)
};
Object.defineProperty(navigator,'usb',{value:usb,configurable:true});
globalThis.mockDisconnect=()=>{for(const listener of listeners)listener({device});};

if (!process.argv[2]) throw new Error('Pass the compiled smoke JS path');
require(require('node:path').resolve(process.argv[2]));
