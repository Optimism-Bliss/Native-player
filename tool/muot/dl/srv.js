// máy chủ file cục bộ: node srv.js <cổng http> <cổng https> <MB> <giới hạn MB/s, 0 = không>
const http=require('http'),https=require('https'),fs=require('fs');
const [,,p1,p2,mb,lim]=process.argv;const SIZE=+mb*1048576,BLK=Buffer.alloc(1<<20);
for(let i=0;i<BLK.length;i+=4)BLK.writeUInt32LE((i*2654435761)>>>0,i);
function serve(req,res){
  if(req.url==='/s/film'){res.writeHead(302,{location:'/cdn/film'});return res.end()}
  const m=/bytes=(\d+)-(\d*)/.exec(req.headers.range||'');let at=m?+m[1]:0;const stop=m&&m[2]?Math.min(SIZE,+m[2]+1):SIZE;
  res.writeHead(m?206:200,{'content-length':stop-at,'accept-ranges':'bytes',...(m?{'content-range':`bytes ${at}-${stop-1}/${SIZE}`}:{})});
  const t0=Date.now(),start=at;
  const push=()=>{while(at<stop){
      if(+lim){const may=(Date.now()-t0)/1000*lim*1048576+start;if(at>=may)return setTimeout(push,4)}
      const o=at%BLK.length,n=Math.min(65536,BLK.length-o,stop-at);at+=n;
      if(!res.write(BLK.subarray(o,o+n)))return res.once('drain',push)}
    res.end()};
  req.on('close',()=>{at=SIZE});push();
}
http.createServer(serve).listen(+p1,'127.0.0.1');
if(+p2)https.createServer({key:fs.readFileSync('key.pem'),cert:fs.readFileSync('cert.pem')},serve).listen(+p2,'127.0.0.1',()=>console.log('sẵn sàng'));
