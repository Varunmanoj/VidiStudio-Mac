using System.Text.Json;
namespace Vidi_Studio_Windows.Models;
class MainClass {
 static void Check(bool condition) { if (!condition) throw new Exception("Assertion failed"); }
 static void Main() {
  var p=new StudioProject { SelectedLanguage="en" };
  foreach(var text in new[]{"", " \n\t"}) {
   p.Transcript=new(){new() { Text=text }};p.Cues=new(){new() { Text=text }};p.Summary=text;
   foreach(var kind in new[]{"transcript","summary","descriptions","combined"}) Check(!p.CanExportText(kind));
   foreach(var kind in new[]{"transcript","summary","descriptions"}) {
    var result=new LanguageResult{Kind=kind,Payload=JsonSerializer.SerializeToElement(new {transcript=new[]{new{text}},cues=new[]{new{text}},summary=text})};
    Check(!result.HasExportableText);
   }
  }
  p.Transcript=new(){new() { Text="Dialogue" }}; p.Summary="A👨‍👩‍👧‍👦e\u0301\n";
  Check(p.CanExportText("transcript")); Check(!p.CanExportText("combined"));
  Check(p.ContentStatus(0,"en")!.Complete && p.ContentStatus(0,"en")!.Title.Contains("1 Transcript segments"));
  Check(p.ContentStatus(1,"en")!.Title.Contains("4 Summary characters"));
  foreach(var tab in new[]{2,3,4}) Check(!p.ContentStatus(tab,"en")!.Complete && p.ContentStatus(tab,"en")!.Title.Contains("AD audio"));
  foreach(var tab in new[]{0,1,2,3,4}) Check(p.ContentStatuses(tab).Select(status=>status.Language).SequenceEqual(new[]{"en"}));
  Check(p.ContentStatuses(5).Count==0);
  Check(p.ContentStatus(5,"en")==null);
  Console.WriteLine("PASS: actual Windows export predicates, result text gates and per-tab Unicode counts");
 }
}
