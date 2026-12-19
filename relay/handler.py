# One Voice relay: never logs or stores the query or answer.
import base64,hmac,json,os,re,time,urllib.request as U
SYS="You are a voice assistant. Answer in at most two short spoken sentences, no lists, no markdown. Use the search results when given. If they don't answer it, say you couldn't find it."
LANG={"en":"Reply in English.","hi":"Reply in Hindi, in Devanagari script.","hinglish":"Reply in Hinglish: Hindi written in English letters, mixed with English, the way people text in India."}
R=92.42;V=os.environ.get
BAD=[("contact details",r"[\w.%+-]+@[\w-]+\.[\w.-]+|https?://|www\.|\+91|\b[6-9]\d{9}\b"),("secret word",r"\b(my|atm|upi)?(pin|otp|password|cvv|passcode|account\s*number|aadhaa?r)s?\b|पिन|पासवर्ड|ओटीपी"),("long number",r"\d{5,}|(?!19|20|१९|२०)\d{4}|\b\d(?:[\s,.-]+\d\b){3,}")]
def guard(q):
 if len(q)>160:return"too long"
 for w,p in BAD:
  if re.search(p,q,re.I):return w
def post(u,b,k):
 with U.urlopen(U.Request(u,json.dumps(b).encode(),{"Content-Type":"application/json",**k}),timeout=6)as f:return json.loads(f.read())
def J(o,ks):return" — ".join(o[k]for k in ks if o.get(k))
def snippets(j):
 a=J(j.get("answerBox")or{},("title","answer","snippet"));d=(j.get("knowledgeGraph")or{}).get("description")
 return"\n".join("- "+x for x in[a,d]+[J(o,("title","snippet","date"))for o in(j.get("organic")or[])[:4]]if x)
def lambda_handler(e,_):
 t=time.time();s=False
 def out(c,b):
  m=int((time.time()-t)*1000);print(json.dumps({"ok":c==200,"search":s,"latencyMs":m,"status":c}))
  if c==200:b["latencyMs"]=m
  return{"statusCode":c,"body":json.dumps(b,ensure_ascii=False)}
 try:
  T=V("RELAY_TOKEN","")
  if not T or not hmac.compare_digest((e.get("headers")or{}).get("x-onevoice-token","").encode(),T.encode()):return out(401,{"error":"unauthorized"})
  b=e.get("body")or""
  if e.get("isBase64Encoded"):b=base64.b64decode(b).decode()
  try:
   d=json.loads(b);q=d["query"].strip();l=d.get("replyLang","en");n=max(5,min(int(d.get("maxWords",40)),80))
   assert d.get("v",1)==1 and q and l in LANG
  except Exception:return out(400,{"error":"bad request"})
  w=guard(q)
  if w:return out(400,{"error":"blocked","reason":w})
  g=V("GEMINI_API_KEY");k=V("SERPER_API_KEY");x="";sc=0
  if not g:return out(503,{"error":"GEMINI_API_KEY not set"})
  if d.get("needsSearch")is True and k:
   s=True;sc=.001*R
   try:x=snippets(post("https://google.serper.dev/search",{"q":q,"gl":"in","num":5},{"X-API-KEY":k}))
   except Exception:pass
  u=(f"Search results:\n{x}\n\n"if x else"")+f"Question: {q}\n{LANG[l]} At most {n} words."
  try:j=post("https://generativelanguage.googleapis.com/v1beta/models/%s:generateContent"%(V("GEMINI_MODEL")or"gemini-3.5-flash-lite"),{"systemInstruction":{"parts":[{"text":SYS}]},"contents":[{"role":"user","parts":[{"text":u}]}],"generationConfig":{"maxOutputTokens":160,"temperature":.3}},{"x-goog-api-key":g})
  except Exception as z:return out(502,{"error":"gemini %s"%getattr(z,"code","unreachable")})
  c=(j.get("candidates")or[{}])[0];m=j.get("usageMetadata")or{}
  a="".join(p.get("text","")for p in(c.get("content")or{}).get("parts")or[]).strip().replace("*","")
  i=m.get("promptTokenCount",0);o=m.get("candidatesTokenCount",0)+m.get("thoughtsTokenCount",0);mc=(i*.3+o*2.5)/1e6*R
  if not a:return out(502,{"error":"empty answer"})
  return out(200,{"text":a,"costINR":sc+mc,"searchCostINR":sc,"modelCostINR":mc,"inTokens":i,"outTokens":o})
 except Exception:return out(500,{"error":"internal"})
