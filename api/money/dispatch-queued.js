const {json,paystack,supabaseRest,PAYSTACK_SECRET_KEY}=require("../../lib/izandla-money");
module.exports=async function handler(req,res){
 if(req.method!=="GET"){res.setHeader("Allow","GET");return json(res,405,{error:"Method not allowed"});}
 const secret=process.env.CRON_SECRET||"";
 if(!secret||req.headers.authorization!=="Bearer "+secret)return json(res,401,{error:"Cron authentication required."});
 if(!PAYSTACK_SECRET_KEY)return json(res,503,{error:"Paystack is not configured."});
 try{
  const queued=await supabaseRest("izandla_money_payouts?select=id,user_id,amount,status,provider_reference&status=eq.queued&order=created_at.asc&limit=10");
  const results=[];
  for(const payout of queued){
   let accepted=false;
   const claimed=await supabaseRest("izandla_money_payouts?id=eq."+encodeURIComponent(payout.id)+"&status=eq.queued",{method:"PATCH",body:{status:"processing"},prefer:"return=representation"});
   if(!claimed.length)continue;
   try{
    const recipients=await supabaseRest("izandla_money_recipients?select=recipient_code&user_id=eq."+encodeURIComponent(payout.user_id));
    if(!recipients[0]?.recipient_code)throw new Error("No verified payout destination.");
    const reference=payout.provider_reference||("izm-"+String(payout.id).replace(/-/g,""));
    if(!payout.provider_reference)await supabaseRest("izandla_money_payouts?id=eq."+encodeURIComponent(payout.id),{method:"PATCH",body:{provider_reference:reference}});
    const amount=Math.round(Number(payout.amount)*100);
    if(!Number.isSafeInteger(amount)||amount<10000)throw new Error("Invalid payout amount.");
    const transfer=await paystack("/transfer",{body:{source:"balance",amount,currency:"ZAR",recipient:recipients[0].recipient_code,reference,reason:"Izandla One approved activity earnings"}});
    accepted=true;
    const data=transfer.data||{};
    const update={status:"processing",provider_reference:reference,provider_transfer_code:data.transfer_code||null,failure_reason:data.status==="otp"?"Paystack OTP approval is required; automated release is not enabled yet.":null};
    await supabaseRest("izandla_money_payouts?id=eq."+encodeURIComponent(payout.id),{method:"PATCH",body:update});
    if(data.status==="success"){
     await supabaseRest("izandla_money_payouts?id=eq."+encodeURIComponent(payout.id),{method:"PATCH",body:{status:"paid",processed_at:new Date().toISOString(),failure_reason:null}});
     await supabaseRest("izandla_money_ledger?source_type=eq.payout&source_id=eq."+encodeURIComponent(payout.id)+"&entry_type=eq.debit",{method:"PATCH",body:{status:"paid"}});
    }
    results.push({id:payout.id,status:data.status||"processing"});
   }catch(e){
    if(!accepted&&!e.uncertain){
     await supabaseRest("izandla_money_payouts?id=eq."+encodeURIComponent(payout.id),{method:"PATCH",body:{status:"failed",failure_reason:String(e.message||e).slice(0,250),processed_at:new Date().toISOString()}});
     await supabaseRest("izandla_money_ledger?source_type=eq.payout&source_id=eq."+encodeURIComponent(payout.id)+"&entry_type=eq.debit",{method:"PATCH",body:{status:"reversed"}});
    }
    results.push({id:payout.id,status:accepted||e.uncertain?"processing":"failed"});
   }
  }
  return json(res,200,{ok:true,processed:results.length,results});
 }catch(e){return json(res,e.status||500,{error:e.message||"Queue processing failed."});}
};