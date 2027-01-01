/* 단톡방 "코트 예약현황" 글 읽기 — 헤이리 앱(index.html)과 공동 현황판(board.html)이 같이 써요.
   StatusParser.parse(글,{today,our,courts}) → {club, posted, bad, days:[{date,note,joint,type,label,ours,courts:[{court,ranges}]}]} */
window.StatusParser=(function(){
'use strict';
const pad=n=>String(n).padStart(2,'0');
const BT_NAME={club:'타 클럽',joint:'공동 사용',monthly:'월례대회'};
/* 카톡에서 복사할 때 붙는 "[이름] [오후 3:15]", "2027년 1월 1일 오후 3:15, 이름 :" 과 날짜 구분선을 지우고 18:00 → 18 */
function clean(t){
  return String(t||'').split(/\r?\n/).map(l=>{
    if(/^\s*-{3,}.*\d{4}년.*-{3,}\s*$/.test(l)||/^\s*\d{4}년\s*\d{1,2}월\s*\d{1,2}일\s*[월화수목금토일]요일\s*$/.test(l))return '';
    return l.replace(/^\s*\[[^\]]+\]\s*\[(?:오전|오후)\s*\d{1,2}:\d{2}\]\s*/,'')
      .replace(/^\s*\d{4}[년.]\s*\d{1,2}[월.]\s*\d{1,2}[일.]?\s*(?:오전|오후)\s*\d{1,2}:\d{2}\s*,\s*[^:]{1,30}\s:\s*/,'')
      .replace(/(\d{1,2}):00(?!\d)/g,'$1');
  }).join('\n');
}
function sentenceParse(text,out,opt){
  const t=opt.today,ty=+t.slice(0,4),tm=+t.slice(5,7);
  const flat=text.replace(/\s+/g,' ');
  const dm=[...flat.matchAll(/(\d{1,2})\s*(?:월|\/)\s*(\d{1,2})\s*일?/g)].filter(m=>+m[1]>=1&&+m[1]<=12&&+m[2]>=1&&+m[2]<=31);
  if(!dm.length)return;
  const hr=(ap,h)=>{h=+h;if(ap==='오후'&&h<12)h+=12;if(ap==='오전'&&h===12)h=0;return h};
  const ranges=[];
  for(const m of flat.matchAll(/(오전|오후)?\s*(\d{1,2})\s*시?\s*(?:부터|~|-|–)\s*(오전|오후)?\s*(\d{1,2})\s*시/g)){
    const ap1=m[1]||'',ap2=m[3]||ap1;let a=hr(ap1,m[2]),b=hr(ap2,m[4]);
    if(!ap1&&!m[3]&&a<6)a+=12;if(!ap2&&b<a)b+=12;if(b<=a&&b+12<=22)b+=12;
    if(a>=6&&b<=22&&b>a)ranges.push([a,b]);
  }
  if(/전\s*시간|하루\s*종일|종일/.test(flat)&&!ranges.length)ranges.push([6,22]);
  const cm=flat.match(/((?:\d\s*번?\s*(?:,|，|·|및|와|과|\s)\s*)*\d)\s*번\s*(?:코트)?/)||flat.match(/코트\s*((?:\d\s*[,，·\s]\s*)*\d)/);
  if(!ranges.length||!cm)return;
  const courts=[...new Set(cm[1].match(/\d/g).map(Number))].filter(c=>c>=1&&c<=(opt.courts||6));
  const cl=flat.replace(/안녕하세요[.!?\s]*/,'').match(/([가-힣A-Za-z]{2,10})\s*(?:클럽\s*)?(?:총무|회장|부회장|경기이사|클럽)/)||flat.match(/([가-힣A-Za-z]{2,10})\s*(?:월\s*대|월례|공동)/);
  out.club=cl?cl[1]:'';
  let prevM=0,yy=ty;
  out.days=[];
  for(const m of dm){
    const mo=+m[1];if(!prevM){if(mo<tm-6)yy=ty+1}else if(mo<prevM)yy++;prevM=mo;
    const date=`${yy}-${pad(mo)}-${pad(+m[2])}`;
    if(out.days.some(d=>d.date===date))continue;
    out.days.push({date,note:'',sent:true,joint:/공동/.test(flat),jointLabel:'',ours:[],courts:courts.map(c=>({court:c,ranges:ranges.slice()}))});
  }
}
function parse(text,opt){
  text=clean(text);
  const out={club:'',days:[],posted:[],bad:[]};
  const t=opt.today,ty=+t.slice(0,4),tm=+t.slice(5,7);
  const HDR=/^[^\d\n]*?(\d{1,2})\s*(?:월|\/)\s*(\d{1,2})\s*일?(?!\s*번)(?![\d])/;
  let cur=null,prevM=0,yy=ty,pre=[];
  for(const raw of text.split(/\r?\n/)){
    const line=raw.trim();if(!line)continue;
    if(!/^\d\s*번/.test(line)){
      const h=line.match(HDR);
      if(h&&+h[1]>=1&&+h[1]<=12&&+h[2]>=1&&+h[2]<=31){
        const m=+h[1];
        if(!prevM){yy=ty;if(m<tm-6)yy=ty+1}else if(m<prevM)yy++;
        prevM=m;
        cur={date:`${yy}-${pad(m)}-${pad(+h[2])}`,note:'',joint:false,jointLabel:'',courts:[],ours:[]};
        out.days.push(cur);
        const rest=line.slice(h[0].length);
        const mm=rest.match(/\*\s*(?:메모\s*[:：])?\s*(.+)$/);
        if(mm)cur.note=mm[1].trim();
        else if(/공동/.test(rest))cur.joint=true;
        continue;
      }
    }
    const cm=line.match(/^(\d)\s*번\s*[:：]?\s*(.*)$/);
    if(cm&&cur){
      const court=+cm[1],val=cm[2].trim(),ranges=[];
      /* 칸마다: "08-12 헤이리 / 16-18 세컨윈드, 10-12 아너스(공동)" */
      for(const seg of val.split(/[\/,，]/)){
        const sg=seg.trim();if(!sg)continue;
        let a,b,restTxt;
        const tm=sg.match(/(\d{1,2})\s*(?:시)?\s*[-~–]\s*(\d{1,2})\s*시?/);
        if(tm){a=+tm[1];b=+tm[2];restTxt=sg.slice(tm.index+tm[0].length)}
        else if(/전\s*시간/.test(sg)){a=6;b=22;restTxt=sg.replace(/전\s*시간/,'')}
        else{if(/\d/.test(sg))out.bad.push(line);continue}
        if(!(a>=6&&b<=22&&b>a)){out.bad.push(line);continue}
        const joint=/공동/.test(restTxt);
        const club=restTxt.replace(/\(?\s*공동\s*(사용)?\s*\)?/g,'').replace(/[()（）]/g,'').trim();
        if(club&&club===opt.our){cur.ours.push({court,a,b});continue}
        if(/^(예약됨|예약|미확인|클럽\s*미확인|타\s*클럽)$/.test(club)){ranges.push(joint?[a,b,{club:'',joint}]:[a,b]);continue}
        ranges.push(club||joint?[a,b,{club,joint}]:[a,b]);
      }
      if(ranges.length)cur.courts.push({court,ranges});
      continue;
    }
    const em=line.match(/^[•·\-*▪●○]\s*(.+)$/);
    if(em){
      if(!cur){pre.push(em[1]);continue}
      if(/공동/.test(em[1])){cur.joint=true;const l=em[1].replace(/\(?\s*공동\s*사용\s*\)?/,'').trim();if(l)cur.jointLabel=l}
      else cur.note=(cur.note?cur.note+' ':'')+em[1].trim();
      continue;
    }
    if(!cur){
      const po=line.match(/올린\s*클럽\s*[:：]\s*(.+)$/);
      if(po){out.posted=po[1].split(/[,，+·\s]+/).map(x=>x.trim()).filter(Boolean);continue}
      const plus=line.replace(/안녕하세요[?？!.\s]*/,'').trim();
      if(/[+＋]/.test(plus)&&!/\d/.test(plus)){out.posted=plus.split(/[+＋,，]/).map(x=>x.trim()).filter(Boolean);continue}
      const rest=line.replace(/안녕하세요[?？!.\s]*/,'').replace(/코트\s*예약\s*현황\s*(입니다)?[.\s]*/,'').replace(/\[|\]/g,'').trim();
      if(rest&&rest.length<=14&&!/\d/.test(rest))out.club=rest;
    }
  }
  if(out.club&&!out.posted.length)out.posted=[out.club];
  if(!out.club&&pre.length)out.club=pre[0].replace(/\(?\s*공동\s*사용\s*\)?/,'').trim();
  /* 문장형 공지: "1월 9일 … 오후 1시부터 5시까지 1,2,3번 코트" */
  if(!out.days.some(d=>d.courts.length))sentenceParse(text,out,opt);
  out.days.forEach(d=>{
    if(!d.type)d.type=d.joint?'joint':(/월\s*대|월례/.test(d.sent?text:(d.note||''))?'monthly':'club');
    d.label=d.joint?(d.jointLabel||out.club||'공동 사용'):(out.club||BT_NAME[d.type]);
  });
  return out;
}
return {parse};
})();
