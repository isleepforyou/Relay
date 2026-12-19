using System;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.WebSockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Collections.Generic;
using System.Web.Script.Serialization;

class ServiceCheck {
 public static int Main(){
  ServicePointManager.SecurityProtocol=SecurityProtocolType.Tls12;
  try{return Check().GetAwaiter().GetResult();}
  catch(Exception e){Console.WriteLine("Check unavailable: "+e.GetType().Name);return 1;}
 }
 static async Task<int> Check(){
  string path=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"RelayDictation","settings.bin");
  string[] fields=Relay.Decode(File.ReadAllBytes(path)).Split('\n');
  if(string.IsNullOrWhiteSpace(fields[0])){Console.WriteLine("Missing ElevenLabs key");return 1;}
  Console.WriteLine("Settings decrypted. Sample mode: "+(fields.Length>4&&fields[4]=="1"));
  var js=new JavaScriptSerializer();
  using(var client=new HttpClient(new HttpClientHandler{AllowAutoRedirect=false})){
   client.Timeout=TimeSpan.FromSeconds(12);
   client.DefaultRequestHeaders.Add("xi-api-key",fields[0]);
   var response=await client.GetAsync("https://api.elevenlabs.io/v1/user/subscription");
   if(response.IsSuccessStatusCode){
    var sub=js.Deserialize<Dictionary<string,object>>(await response.Content.ReadAsStringAsync());
    foreach(var name in new[]{"tier","status","character_count","character_limit","can_extend_character_limit","next_character_count_reset_unix"})if(sub.ContainsKey(name))Console.WriteLine(name+" = "+sub[name]);
   }else {
    string error=await response.Content.ReadAsStringAsync();
    Console.WriteLine("Subscription query HTTP "+(int)response.StatusCode+
     (error.Contains("missing_permissions")||error.Contains("user_read")?" (missing read permission)":""));
   }
  }
  using(var ws=new ClientWebSocket())
  using(var timeout=new CancellationTokenSource(12000)){
   ws.Options.SetRequestHeader("xi-api-key",fields[0]);
   await ws.ConnectAsync(new Uri(new Speech{Cleanup=fields.Length<6||fields[5]!="0"}.SessionUrl),timeout.Token);
   var bytes=new byte[32768];
   var msg=await ws.ReceiveAsync(new ArraySegment<byte>(bytes),timeout.Token);
   var content=js.Deserialize<Dictionary<string,object>>(Encoding.UTF8.GetString(bytes,0,msg.Count));
   bool ready=(string)content["message_type"]=="session_started";
   Console.WriteLine("Scribe session accepted without audio: "+ready);
   return ready?0:1;
  }
 }
}
