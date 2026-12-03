const {json,paystack}=require("../../lib/izandla-money");
module.exports=async function handler(req,res){
 if(req.method!=="GET"){res.setHeader("Allow","GET");return json(res,405,{error:"Method not allowed"});}
 try{
  const result=await paystack("/bank?currency=ZAR&perPage=100",{method:"GET"});
  const banks=(result.data||[]).map(b=>({name:b.name,code:String(b.code)})).filter(b=>b.name&&b.code);
  return json(res,200,{banks});
 }catch(e){return json(res,e.status||500,{error:e.message});}
};