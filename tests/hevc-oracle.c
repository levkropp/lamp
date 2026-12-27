/* Test-only: the HEVC configuration and packet checker on protected memory. */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#if defined(_WIN32)
#include <windows.h>
#define ABI
#else
#include <sys/mman.h>
#include <unistd.h>
#if defined(__APPLE__)
#define ABI
#else
#define ABI __attribute__((ms_abi))
#endif
#endif
extern int ABI hevc_open(void*,const void*,uint64_t);
extern int ABI hevc_packet(void*,const void*,uint64_t);
#define CHECK(x) do{checks++;if(!(x)){fprintf(stderr,"hevc line %d: %s\n",__LINE__,#x);exit(2);}}while(0)
static uint64_t checks;
typedef struct{unsigned char before[64],ctx[1024],after[64];}Context;
static uint32_t u32(const unsigned char*p){uint32_t v;memcpy(&v,p,4);return v;}
static uint64_t u64(const unsigned char*p){uint64_t v;memcpy(&v,p,8);return v;}
static unsigned char*edge;static size_t room;
/* Input ends exactly at an inaccessible page. */
static void guard(void){
    room=1<<20;
#if defined(_WIN32)
    unsigned char*p=VirtualAlloc(0,room+65536,MEM_RESERVE,PAGE_NOACCESS);CHECK(p&&VirtualAlloc(p,room,MEM_COMMIT,PAGE_READWRITE));
#else
    unsigned char*p=mmap(0,room+65536,PROT_NONE,MAP_PRIVATE|MAP_ANON,-1,0);CHECK(p!=MAP_FAILED&&!mprotect(p,room,PROT_READ|PROT_WRITE));
#endif
    edge=p+room;}
static const unsigned char*place(const unsigned char*p,size_t n){CHECK(n<=room);memcpy(edge-n,p,n);return edge-n;}
static void fresh(Context*c){memset(c,0xa5,sizeof*c);}
static void intact(Context*c){for(int i=0;i<64;i++)CHECK(c->before[i]==0xa5&&c->after[i]==0xa5);}
static uint64_t mix(uint64_t h,uint64_t v){return (h^v)*1099511628211ull;}
/* File: u32 configuration bytes, configuration, then u32 bytes + packet each. */
int main(int argc,char**argv){
    CHECK(argc==3);FILE*f=fopen(argv[1],"rb");CHECK(f);CHECK(!fseek(f,0,SEEK_END));long n=ftell(f);CHECK(n>=4&&!fseek(f,0,SEEK_SET));
    unsigned char*d=malloc(n);CHECK(d&&fread(d,1,n,f)==(size_t)n);fclose(f);guard();
    uint32_t size=u32(d);CHECK(size<=n-4u);static Context c;
    if(!strcmp(argv[2],"--guard")){
        unsigned char*copy=malloc(size+1);uint64_t h=1469598103934665603ull,opened=0;uint32_t seed=0x48455643;
        for(uint32_t cut=0;cut<=size;cut++){fresh(&c);int r=hevc_open(c.ctx,place(d+4,cut),cut);intact(&c);CHECK(r==(u32(c.ctx+4)==1)&&(r||u32(c.ctx)));CHECK(cut<size?!r:r);h=mix(h,u32(c.ctx));}
        for(int i=0;i<20000;i++){memcpy(copy,d+4,size);for(int k=0;k<1+i%3;k++){seed=seed*1664525+1013904223;copy[(seed>>8)%size]^=1<<(seed&7);}
            fresh(&c);int r=hevc_open(c.ctx,place(copy,size),size);intact(&c);opened+=r;h=mix(h,u32(c.ctx)|(uint64_t)r<<32);
            if(r){CHECK(u32(c.ctx+12)<=32&&u32(c.ctx+24)&&u32(c.ctx+28)&&u32(c.ctx+24)<=u32(c.ctx+16)&&u32(c.ctx+16)<=8192);for(uint32_t k=0;k<u32(c.ctx+12);k++){uint64_t a=u64(c.ctx+128+k*16),b=u64(c.ctx+136+k*16);CHECK(a>=(uintptr_t)(edge-size)&&b<=size&&a+b<=(uintptr_t)edge);}}}
        /* Packets: every prefix and mutation of the first ones, from a ready state. */
        static Context ready;fresh(&ready);CHECK(hevc_open(ready.ctx,d+4,size)==1);long at=4+size;uint64_t accepted=0,tried=0;
        for(int p=0;p<6&&at+4<=n;p++){uint32_t m=u32(d+at);const unsigned char*q=d+at+4;at+=4+m;unsigned char*w=malloc(m+1);
            for(uint32_t cut=0;cut<=m;cut++){c=ready;int r=hevc_packet(c.ctx,place(q,cut),cut);intact(&c);CHECK(r==1||(r==-1&&u32(c.ctx)));accepted+=r==1;tried++;h=mix(h,u32(c.ctx+52)|(uint64_t)u32(c.ctx)<<32);}
            for(int i=0;i<4000;i++){memcpy(w,q,m);for(int k=0;k<1+i%3;k++){seed=seed*1664525+1013904223;w[(seed>>8)%m]^=1<<(seed&7);}c=ready;int r=hevc_packet(c.ctx,place(w,m),m);intact(&c);accepted+=r==1;tried++;h=mix(h,u32(c.ctx+52)|(uint64_t)u32(c.ctx)<<32);}
            free(w);}
        printf("{\"result\":\"passed\",\"checks\":%llu,\"opened\":%llu,\"packets\":%llu,\"accepted\":%llu,\"fingerprint\":\"%016llx\"}\n",(unsigned long long)checks,(unsigned long long)opened,(unsigned long long)tried,(unsigned long long)accepted,(unsigned long long)h);return 0;}
    fresh(&c);int r=hevc_open(c.ctx,place(d+4,size),size);intact(&c);
    if(!r){printf("{\"error\":%u}\n",u32(c.ctx));CHECK(hevc_packet(c.ctx,d,4)==-1);return 0;}
    /* Borrowed sets must stay mapped: open again from stable memory. */
    fresh(&c);CHECK(hevc_open(c.ctx,d+4,size)==1);intact(&c);
    printf("{\"length\":%u,\"coded\":[%u,%u],\"visible\":[%u,%u],\"origin\":[%u,%u],\"depth\":%u,\"layers\":%u,\"sets\":[",u32(c.ctx+8),u32(c.ctx+16),u32(c.ctx+20),u32(c.ctx+24),u32(c.ctx+28),u32(c.ctx+32),u32(c.ctx+36),u32(c.ctx+40),u32(c.ctx+44));
    for(uint32_t k=0;k<u32(c.ctx+12);k++)printf("%s[%llu,%llu]",k?",":"",(unsigned long long)(u64(c.ctx+128+k*16)-(uintptr_t)(d+4)),(unsigned long long)u64(c.ctx+136+k*16));
    printf("],\"packets\":[");
    int first=1;for(long at=4+size;at+4<=n;){uint32_t m=u32(d+at);CHECK(m<=n-at-4);const unsigned char*q=place(d+at+4,m);at+=4+m;uint64_t before=u64(c.ctx+56);r=hevc_packet(c.ctx,q,m);intact(&c);
        if(r==1){CHECK(u64(c.ctx+56)==before+1);printf("%s[%u,%u]",first?"":",",u32(c.ctx+48),u32(c.ctx+52));}
        else{CHECK(r==-1&&u32(c.ctx)&&u64(c.ctx+56)==before);printf("%s%u",first?"":",",u32(c.ctx));CHECK(hevc_packet(c.ctx,q,m)==-1);break;}first=0;}
    printf("],\"checks\":%llu}\n",(unsigned long long)checks);free(d);return 0;}
