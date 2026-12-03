const {json,requireUser,paystack,supabaseRest,PAYSTACK_SECRET_KEY}=require("../../lib/izandla-money");
module.exports=async function handler(req,res){
 if(req.method!=="POST"){res.setHeader("Allow","POST");return json(res,405,{error:"Method not allowed"});}
 let payout=null,providerAccepted=false;
 try{
  const user=await requireUser(req),id=String(req.body?.payout_id||"");
  if(!PAYSTACK_SECRET_KEY)return json(res,503,{error:"Automatic payouts are not enabled yet. Izandla must add its Paystack secret key to Vercel server environment variables."});
  if(!/^[0-9a-f-]{36}$/i.test(id))return json(res,400,{error:"A valid payout ID is required."});
  const rows=await supabaseRest("izandla_money_payouts?select=id,user_id,amount,status,provider_reference&id=eq."+encodeURIComponent(id)+"&user_id=eq."+encodeURIComponent(user.id));
  payout=rows[0];
  if(!payout)return json(res,404,{error:"Payout not found."});
  if(payout.status==="processing"||payout.status==="paid")return json(res,200,{ok:true,status:payout.status,message:"This payout has already been submitted to Paystack."});
  if(payout.status!=="queued")return json(res,409,{error:"This payout is not in the queue."});
  const recipients=await supabaseRest("izandla_money_recipients?select=recipient_code&user_id=eq."+encodeURIComponent(user.id));
  if(!recipients[0]?.recipient_code)return json(res,409,{error:"Add and verify a bank destination before payout."});
  // Claim the queued row before contacting Paystack so simultaneous requests cannot double-send it.
  const claimed=await supabaseRest("izandla_money_payouts?id=eq."+encodeURIComponent(id)+"&status=eq.queued",{method:"PATCH",body:{status:"processing"},prefer:"return=representation"});
  if(!claimed.length)return json(res,409,{error:"Another process has already claimed this payout."});
  const reference=payout.provider_reference||("izm-"+id.replace(/-/g,""));
  if(!payout.provider_reference)await supabaseRest("izandla_money_payouts?id=eq."+encodeURIComponent(id),{method:"PATCH",body:{provider_reference:reference}});
  const amount=Math.round(Number(payout.amount)*100);
  if(!Number.isSafeInteger(amount)||amount<10000)throw new Error("Payout amount is below R100 or invalid.");
  const transfer=await paystack("/transfer",{body:{source:"balance",amount,currency:"ZAR",recipient:recipients[0].recipient_code,reference,reason:"Izandla One approved activity earnings"}});
  providerAccepted=true;
  const data=transfer.data||{};
  await supabaseRest("izandla_money_payouts?id=eq."+encodeURIComponent(id),{method:"PATCH",body:{status:"processing",provider_transfer_code:data.transfer_code||null,provider_reference:reference,failure_reason:data.status==="otp"?"Paystack OTP approval is required; automated release is not enabled yet.":null}});
  if(data.status==="success"){
   await supabaseRest("izandla_money_payouts?id=eq."+encodeURIComponent(id),{method:"PATCH",body:{status:"paid",processed_at:new Date().toISOString(),failure_reason:null}});
   await supabaseRest("izandla_money_ledger?source_type=eq.payout&source_id=eq."+encodeURIComponent(id)+"&entry_type=eq.debit",{method:"PATCH",body:{status:"paid"}});
   return json(res,200,{ok:true,status:"paid",message:"Paystack confirmed the transfer."});
  }
  return json(res,202,{ok:true,status:"processing",message:data.status==="otp"?"Paystack requires OTP approval. Turn on the approved automated transfer setting before expecting automatic payouts.":"Paystack accepted the transfer. Final status will arrive by webhook."});
 }catch(e){
  if(payout?.id&&!providerAccepted&&!e.uncertain){
   try{
    await supabaseRest("izandla_money_payouts?id=eq."+encodeURIComponent(payout.id),{method:"PATCH",body:{status:"failed",failure_reason:String(e.message||"Transfer failed").slice(0,300),processed_at:new Date().toISOString()}});
    await supabaseRest("izandla_money_ledger?source_type=eq.payout&source_id=eq."+encodeURIComponent(payout.id)+"&entry_type=eq.debit",{method:"PATCH",body:{status:"reversed"}});
   }catch(_){}
  }
  return json(res,e.status||500,{error:e.message||"Payout could not be processed."});
 }
};