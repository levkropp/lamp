/* Test-only: the VP9 and AV1 packet checkers on protected memory. PACKET_AV1
   selects the second. File: u32 configuration bytes, configuration, then
   u32 bytes + packet each. */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#if defined(_WIN32)
#include <windows.h>
#define ABI
#else
#include <sys/mman.h>
#if defined(__APPLE__)
#define ABI
#else
#define ABI __attribute__((ms_abi))
#endif
#endif
#ifdef PACKET_AV1
extern int ABI av1_open(void*,const void*,uint64_t);
extern int ABI av1_packet(void*,const void*,uint64_t);
#define OPEN av1_open
#define PACKET av1_packet
#define EXTRA {160,164,168,172}
#define SLOTS 176
#else
extern int ABI vp9_open(void*,const void*,uint64_t);
extern int ABI vp9_packet(void*,const void*,uint64_t);
#define OPEN vp9_open
#define PACKET vp9_packet
#define EXTRA {104,96,100,96}
#define SLOTS 108
#endif
#define CHECK(x) do{checks++;if(!(x)){fprintf(stderr,"packet-check line %d: %s\n",__LINE__,#x);exit(2);}}while(0)
static uint64_t checks;
typedef struct{unsigned char before[64],ctx[1024],after[64];}Context;
static uint32_t u32(const unsigned char*p){uint32_t v;memcpy(&v,p,4);return v;}
static uint64_t u64(const unsigned char*p){uint64_t v;memcpy(&v,p,8);return v;}
static unsigned char*edge;static size_t room;
static void guard(void){
    room=1<<20;
#if defined(_WIN32)
    unsigned char*p=VirtualAlloc(0,room+65536,MEM_RESERVE,PAGE_NOACCESS);CHECK(p&&VirtualAlloc(p,room,MEM_COMMIT,PAGE_READWRITE));
#else
    unsigned char*p=mmap(0,room+65536,PROT_NONE,MAP_PRIVATE|MAP_ANON,-1,0);CHECK(p!=MAP_FAILED&&!mprotect(p,room,PROT_READ|PROT_WRITE));
#endif
    edge=p+room;}
static const unsigned char*place(const unsigned char*p,size_t n){CHECK(n<=room);if(n)memcpy(edge-n,p,n);return edge-n;}
static void intact(Context*c){for(int i=0;i<64;i++)CHECK(c->before[i]==0xa5&&c->after[i]==0xa5);}
static uint64_t mix(uint64_t h,uint64_t v){return (h^v)*1099511628211ull;}
int main(int argc,char**argv){
    CHECK(argc==3);FILE*f=fopen(argv[1],"rb");CHECK(f);CHECK(!fseek(f,0,SEEK_END));long n=ftell(f);CHECK(n>=4&&!fseek(f,0,SEEK_SET));
    unsigned char*d=malloc(n);CHECK(d&&fread(d,1,n,f)==(size_t)n);fclose(f);guard();
    uint32_t size=u32(d);CHECK(size<=n-4u);static Context c;memset(&c,0xa5,sizeof c);
    int r=OPEN(c.ctx,place(d+4,size),size);intact(&c);
    if(!r){CHECK(u32(c.ctx)&&!u32(c.ctx+4)&&PACKET(c.ctx,d,4)==-1);printf("{\"error\":%u}\n",u32(c.ctx));return 0;}
    memset(&c,0xa5,sizeof c);CHECK(OPEN(c.ctx,d+4,size)==1); /* borrowed: stable memory */
    if(!strcmp(argv[2],"--guard")){
        uint64_t h=1469598103934665603ull,accepted=0,tried=0;uint32_t seed=0x56503941;
        for(uint32_t cut=0;cut<size;cut++){static Context x;memset(&x,0xa5,sizeof x);r=OPEN(x.ctx,place(d+4,cut),cut);intact(&x);h=mix(h,u32(x.ctx));}
        for(long at=4+size;at+4<=n;){uint32_t m=u32(d+at);const unsigned char*q=d+at+4;at+=4+m;Context ready=c;static Context x;unsigned char*w=malloc(m+1);
            for(uint32_t cut=0;cut<=m;cut++){x=ready;r=PACKET(x.ctx,place(q,cut),cut);intact(&x);CHECK(r==1||(r==-1&&u32(x.ctx)));accepted+=r==1;tried++;h=mix(h,u32(x.ctx)|(uint64_t)u32(x.ctx+52)<<32);}
            for(int i=0;i<6000;i++){memcpy(w,q,m);for(int k=0;k<1+i%3;k++){seed=seed*1664525+1013904223;w[(seed>>8)%m]^=1<<(seed&7);}
                x=ready;r=PACKET(x.ctx,place(w,m),m);intact(&x);CHECK(r==1||(r==-1&&u32(x.ctx)));CHECK(r!=1||(u32(x.ctx+16)==u32(x.ctx+24)&&(u32(x.ctx+40)==8||u32(x.ctx+40)==10)));accepted+=r==1;tried++;h=mix(h,u32(x.ctx)|(uint64_t)u32(x.ctx+52)<<32);}
            free(w);CHECK(PACKET(c.ctx,q,m)==1);intact(&c);}
        printf("{\"result\":\"passed\",\"tried\":%llu,\"accepted\":%llu,\"checks\":%llu,\"fingerprint\":\"%016llx\"}\n",(unsigned long long)tried,(unsigned long long)accepted,(unsigned long long)checks,(unsigned long long)h);return 0;}
    printf("{\"packets\":[");int first=1;
    for(long at=4+size;at+4<=n;first=0){uint32_t m=u32(d+at);CHECK(m<=n-at-4);const unsigned char*q=d+at+4;at+=4+m;uint64_t before=u64(c.ctx+56);
        static Context x;x=c;int again=PACKET(x.ctx,place(q,m),m);r=PACKET(c.ctx,q,m);intact(&c);CHECK(r==again);
        if(r==1){CHECK(u64(c.ctx+56)==before+1);printf("%s[%u,%u,%u]",first?"":",",u32(c.ctx+48),u32(c.ctx+52),u32(c.ctx+SLOTS));}
        else{CHECK(r==-1&&u32(c.ctx)&&u64(c.ctx+56)==before);printf("%s%u",first?"":",",u32(c.ctx));CHECK(PACKET(c.ctx,q,m)==-1);break;}}
    static const int extra[4]=EXTRA;printf("],\"size\":[%u,%u],\"visible\":[%u,%u],\"depth\":%u,\"extra\":[%u,%u,%u,%u],\"checks\":%llu}\n",u32(c.ctx+16),u32(c.ctx+20),u32(c.ctx+24),u32(c.ctx+28),u32(c.ctx+40),
        u32(c.ctx+extra[0]),u32(c.ctx+extra[1]),u32(c.ctx+extra[2]),u32(c.ctx+extra[3]),(unsigned long long)checks);free(d);return 0;}
