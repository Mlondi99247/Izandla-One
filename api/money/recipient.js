const {json,requireUser,paystack,supabaseRest}=require("../../lib/izandla-money");
module.exports=async function handler(req,res){
 if(req.method!=="POST"){res.setHeader("Allow","POST");return json(res,405,{error:"Method not allowed"});}
 try{
  const user=await requireUser(req),body=req.body||{};
  const name=String(body.account_name||"").trim();
  const account=String(body.account_number||"").replace(/\s+/g,"");
  const bankCode=String(body.bank_code||"").trim();
  if(name.length<2||name.length>100||!/^\d{5,20}$/.test(account)||!/^[A-Za-z0-9_-]{2,20}$/.test(bankCode)){
   return json(res,400,{error:"Enter a valid account holder name, account number and bank selection."});
  }
  const created=await paystack("/transferrecipient",{body:{type:"basa",name,account_number:account,bank_code:bankCode,currency:"ZAR"}});
  const data=created.data||{};
  if(!data.recipient_code)throw new Error("Paystack did not return a verified recipient code.");
  const record={user_id:user.id,recipient_code:data.recipient_code,account_name:name,bank_name:data.details?.bank_name||"Bank account",account_last4:account.slice(-4),currency:"ZAR",verified_at:new Date().toISOString(),updated_at:new Date().toISOString()};
  await supabaseRest("izandla_money_recipients?on_conflict=user_id",{method:"POST",body:record,prefer:"resolution=merge-duplicates,return=representation"});
  // A verified destination can immediately release an existing R100+ approved balance into the payout queue.
  await supabaseRest("rpc/izandla_money_queue_auto_payout",{method:"POST",body:{p_user_id:user.id},prefer:"return=representation"});
  return json(res,200,{ok:true,bank_name:record.bank_name,account_name:name,account_last4:record.account_last4,message:"Payout destination saved securely. Any eligible balance has been queued for payout."});
 }catch(e){return json(res,e.status||500,{error:e.message});}
};