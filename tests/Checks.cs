using System;
using System.Runtime.InteropServices;
using System.Web.Script.Serialization;
using System.Collections.Generic;
class Checks {
 static void Verify(bool ok,string label){if(!ok)throw new Exception(label);Console.WriteLine("PASS "+label);}
 public static void Main(){
 Verify(new Speech().SessionUrl.Contains("&no_verbatim=true"),"clean speech by default");
 Verify(new Speech{Cleanup=false}.SessionUrl==Speech.Endpoint,"original speech opt-out");
 var segments=new Segments();
 for(int i=0;i<3000;i++)segments.Add(3200);
 Verify(Segments.LimitSeconds>300&&segments.Pending==10&&!segments.End(),"five-minute stream, no duplicate ending");
 segments.Add(3200);
 Verify(segments.End()&&segments.Pending==11,"short final segment");
 for(int i=0;i<11;i++)segments.Received();
 Verify(segments.Pending==0,"all segments received");
 Verify(!segments.Add(18*32000)&&!segments.Add(3200,true)&&segments.Add(3200,true),"commit at a pause");
 var idle=new Speech();
 for(int i=0;i<1199;i++)idle.Feed(new byte[3200]);
 Verify(!idle.Abandoned,"short silence keeps recording");
 var voice=new byte[3200];for(int i=1;i<3200;i+=2)voice[i]=10;
 idle.Feed(voice);Verify(!idle.Abandoned,"speech resets silence");
 for(int i=0;i<1200;i++)idle.Feed(new byte[3200]);
 Verify(idle.Abandoned,"two minutes of silence ends recording");
 var tap=new ControlTap();
 Verify(!tap.Update(true,false,false,1)&&tap.Update(true,true,false,110),"Right Ctrl tap");
 tap.Update(true,false,false,200);tap.Update(false,false,false,220);
 Verify(!tap.Update(true,true,false,300),"Ctrl chord ignored");
 tap.Update(true,false,false,400);
 Verify(!tap.Update(true,true,false,910),"long hold ignored");
 Verify(!tap.Update(true,false,true,950)&&!tap.Update(true,true,false,1000),"modified tap ignored");
 Verify(Marshal.SizeOf(typeof(Native.Input))==40,"x64 INPUT");
 var u=Native.Unicode("éç");Verify(u.Length==4 && u[0].scan==233 && u[3].flags==6,"French key events");
 Verify(Speech.Active(new byte[3200])==0,"silence");
 var sound=new byte[3200];for(int i=1;i<3200;i+=2)sound[i]=10;
 Verify(Speech.Active(sound)==5,"audio level");
 var p=new JavaScriptSerializer().Deserialize<Dictionary<string,object>>(Speech.Packet(sound,true));
 Verify((bool)p["commit"] && Convert.FromBase64String((string)p["audio_base_64"]).Length==3200,"commit frame");
 var frame=new JavaScriptSerializer().Deserialize<Dictionary<string,object>>(Speech.Packet(new byte[]{255,255,254},false));
 Verify(!(bool)frame["commit"] && (int)frame["sample_rate"]==16000 && (string)frame["audio_base_64"]=="///+","stream frame and Base64");
 Verify(Speech.Parse("{\"message_type\":\"partial_transcript\",\"text\":\"unfinished\"}")==null,"partial ignored");
 Verify(Speech.Parse("{\"message_type\":\"committed_transcript\",\"text\":\"Déjà\\nready?\\r\"}")=="Déjà ready?","mixed speech and newline removal");
 Verify(Relay.Decode(Relay.Protect("dummy"))=="dummy","Windows per-user encryption");
 }
}
