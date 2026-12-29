const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
// Run: node tools/retail-review/pos-adapter.test.js (no dependencies or generated files).
// This unit fixture executes the actual checked-in POS inline script and orderRules.
const root=path.resolve(__dirname,'..','..');
const app=path.join(root,'Inventory Management System - C# ASP.Net MVC - Complete Source Code-offline - Copy','MYBUSINESS');
const view=fs.readFileSync(path.join(app,'Views','SOSR','Create.cshtml'),'utf8');
const marker='// POS is an alternate input method for the same MVC order form.';
const scripts=Array.from(view.matchAll(/<script>\s*([\s\S]*?)<\/script>/g),m=>m[1]).filter(s=>s.includes(marker));
assert.equal(scripts.length,1,'Expected exactly one POS inline script in Create.cshtml.');
const patch=scripts[0];
const rules=fs.readFileSync(path.join(app,'Content','custom','orderRules.js'),'utf8');
const catalog=[['1','Demo A','5.00','1,2','3','5','1','001','Demo A'],['2','Other &lt;safe&gt;','8.25','4','1','4','1','002','Other <safe>'],['3','Duplicate One','2','2','1','2','1','DUP','Duplicate One'],['4','Duplicate Two','2','2','1','2','1','dup','Duplicate Two'],['5','Zero stock','1','0','1','0','1','ZERO','Zero stock'],['6','Broken pack','1','0','0','0','1','BROKEN','Broken pack']];
let elements={},rows=[],ready=[],active='',submitCalls=0,scrollCalls=0,addedIndex=0,formEvents={};
function el(id='',value='') { return {id,value:String(value),text:'',disabled:false,classes:new Set(),events:{},children:[],type:'element',focus(){active=id}}; }
function get(id){return elements[id] ||= el(id);}
function row(index){ const fields={}; for(const [k,v] of Object.entries({SNo:String(index+1),idn:'',name:'',salePrice:'',quantity:'',isPack:'true',perPack:'',itemTotal:'',saleType:'false'})) {fields[k]=el(k+index,v);elements[k+index]=fields[k]} return {type:'row',fields}; }
class Q {
 constructor(items=[]){this.items=items; this.length=items.length; items.forEach((v,i)=>{this[i]=v});}
 val(v){if(v===undefined)return this.items[0]?.value;this.items.forEach(x=>x.value=String(v));return this;}
 text(v){if(v===undefined)return this.items[0]?.text;this.items.forEach(x=>x.text=String(v));return this;}
 empty(){this.items.forEach(x=>x.children=[]);return this;}
 append(v){this.items.forEach(x=>x.children.push(...v.items));return this;}
 toggleClass(c,v){this.items.forEach(x=>v?x.classes.add(c):x.classes.delete(c));return this;}
 toggle(){return this;} css(){return this;} insertBefore(){get('order-message');return this;}
 prop(k,v){if(v===undefined)return this.items[0]?.[k];this.items.forEach(x=>x[k]=v);return this;}
 is(s){if(s===':disabled')return this.items.some(x=>x.disabled);return false;}
 find(s){if(this.items[0]?.type==='form')return $(s);const prefix=s.match(/\[id\^=["']?([^"'\]]+)/)?.[1];return new Q(this.items.flatMap(o=>Object.values(o.fields||{}).filter(x=>x.id.startsWith(prefix))));}
 closest(){return new Q([elements.SOCreate]);}
 focus(){this.items.forEach(x=>active=x.id);return this;}
 last(){return new Q(this.items.slice(-1));}
 each(fn){this.items.forEach((x,i)=>fn.call(x,i,x));return this;}
 on(ts,...a){const fn=a.at(-1);for(const t of ts.split(' '))this.items.forEach(x=>(x.events[t] ||= []).push(fn));return this;}
 trigger(t,e={}){for(const x of this.items){if(t==='submit'&&x.id==='SOCreate')submitCalls++;for(const fn of x.events[t]||[])fn.call(x,{type:t,...e});}return this;}
}
function $(s){
 if(typeof s==='function'){ready.push(s);return new Q();}
 if(typeof s==='object')return new Q([s]);
 if(s.startsWith('<'))return new Q([el()]);
 if(s==='#selectedProducts tbody tr')return new Q(rows);
 if(s==='#SOCreate #CreateSO')return new Q([get('CreateSO')]);
 return new Q(s.split(',').map(x=>get(x.trim().slice(1))));
}
let windowObj={products:catalog},ctx={window:windowObj,jQuery:$,$,products:catalog,IsReturn:'false',console,document:{getElementById(id){return {scrollIntoView(){scrollCalls++;}}}},Number};
Object.assign(elements,{SOCreate:{...el('SOCreate'),type:'form',submit(){submitCalls++;},addEventListener(t,fn){formEvents[t]=fn;},events:{}}});
get('saleReturn').value='false';get('idnCustomer').value='1';get('discount').value='0';get('PreviousBalance').value='0';get('paid').value='0';get('posUnit').value='false';
rows.push(row(0));$('#addNewRow').on('click',()=>rows.push(row(++addedIndex)));
vm.runInNewContext(rules,ctx);vm.runInNewContext(patch,ctx);ready.forEach(fn=>fn());
let cases=[];
function check(name,test){assert.ok(test,name);cases.push(name);}
function v(id){return get(id).value;}
function scan(val){let prevented=false;$('#posSearch').val(val).trigger('input').trigger('keydown',{key:'Enter',preventDefault(){prevented=true;}});assert.ok(prevented,'scanner Enter must not submit the form');}
function edit(id,val){$('#'+id).val(val);for(const fn of elements.SOCreate.events.input||[])fn.call(get(id),{type:'input'});}
scan('001');
check('barcode leading zero; reuse initial blank row',v('idn0')==='1'&&v('quantity0')==='1'&&rows.length===1&&v('isPack0')==='false');
check('legacy orderRules total and default paid',v('total')==='5.00'&&v('paid')==='5.00'&&!get('CreateSO').disabled);
edit('paid','2.00');scan('001');
check('repeat piece increments same line and preserves manual paid',v('quantity0')==='2'&&rows.length===1&&v('total')==='10.00'&&v('paid')==='2.00');
$('#posUnit').val('true');scan('001');
check('pack adds separate row and aggregate totals',rows.length===2&&v('isPack1')==='true'&&v('quantity1')==='1'&&v('total')==='25.00'&&v('paid')==='2.00');
scan('001');check('aggregate stock cap blocks an extra pack',rows.length===2&&v('quantity1')==='1'&&get('posNotice').text.includes('only 0 additional'));
rows.splice(1,1);windowObj.update_itemTotal();check('delete/recompute keeps manual paid',v('total')==='10.00'&&v('paid')==='2.00');
$('#posUnit').val('false');edit('salePrice0','4.00');scan('001');
check('different custom price retained as another line',rows.length===2&&v('salePrice0')==='4.00'&&v('salePrice2')==='5.00'&&v('total')==='13.00');
scan('DUP');check('duplicate barcode no auto-add',rows.length===2&&get('posNotice').text.includes('Multiple products'));
scan('NONEXISTENT');check('unknown barcode no auto-add',rows.length===2&&get('posNotice').text.includes('No exact barcode'));
scan('ZERO');check('out-of-stock blocked',rows.length===2&&get('posNotice').text.includes('only 0 additional'));
scan('BROKEN');check('invalid pack blocked',rows.length===2&&get('posNotice').text.includes('invalid stock'));
$('#posSearch').val('other').trigger('input');
check('name search single result and plain text label',v('posResults')==='2'&&get('posResults').children.at(-1).text.startsWith('Other <safe>'));
$('#posAddProduct').trigger('click');
check('selected item added from search',rows.length===3&&v('idn3')==='2'&&v('name3')==='Other <safe>'&&v('total')==='21.25');
$('#posReview').trigger('click');check('review payment focuses paid and does not submit',active==='paid'&&scrollCalls===1&&submitCalls===0);
edit('quantity0','0');check('legacy rules reject zero quantity',get('CreateSO').disabled&&get('order-message').text.includes('positive whole quantity'));
const result={status:'pass',scope:'Node DOM-adapter unit fixture executing checked-in POS inline script and orderRules.js; not real browser/IIS/SQL',cases};
console.log(JSON.stringify(result,null,2));
