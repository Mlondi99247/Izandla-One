const crypto=require("crypto");
const {json,supabaseRest,PAYSTACK_SECRET_KEY}=require("../../lib/izandla-money");
module.exports.config={api:{bodyParser:false}};
async function rawBody(req){const chunks=[];for await(const chunk of req)chunks.push(Buffer.isBuffer(chunk)?chunk:Buffer.from(chunk));return Buffer.concat(chunks);}
module.exports=async function handler(req,res){
 if(req.method!=="POST"){res.setHeader("Allow","POST");return json(res,405,{error:"Method not allowed"});}
 try{
  if(!PAYSTACK_SECRET_KEY)throw new Error("Paystack webhook secret is not configured.");
  const raw=await rawBody(req),signature=String(req.headers["x-paystack-signature"]||"");
  const expected=crypto.createHmac("sha512",PAYSTACK_SECRET_KEY).update(raw).digest("hex");
  const a=Buffer.from(signature,"utf8"),b=Buffer.from(expected,"utf8");
  if(a.length!==b.length||!crypto.timingSafeEqual(a,b))return json(res,401,{error:"Invalid webhook signature."});
  const event=JSON.parse(raw.toString("utf8")),type=event.event||"",data=event.data||{};
  if(!["transfer.success","transfer.failed","transfer.reversed"].includes(type))return json(res,200,{received:true,ignored:true});
  const reference=String(data.reference||"");
  if(!reference)return json(res,400,{error:"Transfer reference missing."});
  const rows=await supabaseRest("izandla_money_payouts?select=id,amount,status&id=not.is.null&provider_reference=eq."+encodeURIComponent(reference));
  const payout=rows[0];if(!payout)return json(res,404,{error:"Matching payout not found."});
  if(String(data.currency||"").toUpperCase()!=="ZAR"||Number(data.amount)!==Math.round(Number(payout.amount)*100)){
   return json(res,400,{error:"Transfer amount or currency does not match the payout record."});
  }
  const success=type==="transfer.success",finalStatus=success?"paid":"failed";
  if(["paid","failed","cancelled"].includes(payout.status))return json(res,200,{received:true,duplicate:true});
  await supabaseRest("izandla_money_payouts?id=eq."+encodeURIComponent(payout.id),{method:"PATCH",body:{status:finalStatus,provider_transfer_code:data.transfer_code||null,provider_reference:reference,failure_reason:success?null:"Paystack reported "+type,processed_at:new Date().toISOString()}});
  await supabaseRest("izandla_money_ledger?source_type=eq.payout&source_id=eq."+encodeURIComponent(payout.id)+"&entry_type=eq.debit",{method:"PATCH",body:{status:success?"paid":"reversed"}});
  return json(res,200,{received:true,updated:finalStatus});
 }catch(e){return json(res,500,{error:"Webhook processing failed: "+String(e.message||e).slice(0,180)});}
};
module.exports.config={api:{bodyParser:false}};
