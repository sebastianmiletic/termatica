// Standalone PTY child. Never reads a user's shell or injects OS input events.
#include <libproc.h>
#include <poll.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

static uint64_t now(void) {return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);}
static int report(pid_t pid){
    struct rusage_info_v6 r={0};
    if(proc_pid_rusage(pid,RUSAGE_INFO_V6,(rusage_info_t *)&r))return 1;
    mach_timebase_info_data_t scale;
    mach_timebase_info(&scale);
    uint64_t cpu=(r.ri_user_time+r.ri_system_time)*scale.numer/scale.denom;
    printf("%llu %llu %llu %llu %llu\n",now(),cpu,
           r.ri_phys_footprint,r.ri_energy_nj,r.ri_interrupt_wkups);
    return 0;
}
static int response(void){
    // Ignore unrelated focus/keyboard replies and resynchronize at ESC.
    char buf[64];
    size_t length=0;
    uint64_t deadline=now()+2000000000ULL;
    for(;;){
        uint64_t current=now();
        if(current>=deadline)return 0;
        struct pollfd fd={STDIN_FILENO,POLLIN,0};
        int timeout=(int)((deadline-current+999999)/1000000);
        char byte=0;
        if(poll(&fd,1,timeout)!=1||read(0,&byte,1)!=1)return 0;
        if(byte==27)length=0;
        else if(!length)continue;
        if(length==sizeof(buf)-1){length=0;continue;}
        buf[length++]=byte;
        if(byte=='R'){
            buf[length]=0;
            int row=0,col=0,end=0;
            if(sscanf(buf,"\033[%d;%dR%n",&row,&col,&end)==2&&end==(int)length&&row>0&&col>0)return 1;
            length=0;
        }
    }
}
#ifndef BURST_LINES
#define BURST_LINES 16
#endif
static int sample(FILE *log,int lines){
    uint64_t start=now();
#if CHANGING
    static unsigned sequence;
    for(int i=0;i<lines;i++)printf("tool output %010u \033[32mOK\033[m  abcdefghijklmnopqrstuvwxyz\r\n",sequence++);
#else
    for(int i=0;i<lines;i++)fputs("tool output 0123456789 \033[32mOK\033[m  abcdefghijklmnopqrstuvwxyz\r\n",stdout);
#endif
    fputs("\033[6n",stdout);fflush(stdout);
    if(!response()){fputs("timeout\n",log);fclose(log);return 0;}
    fprintf(log,"%llu\n",now()-start);
    return 1;
}
int main(int argc,char **argv){
    uint64_t start=now();
    if(argc==1){printf("%llu\n",start);return 0;}
    if(argc==3&&!strcmp(argv[1],"stats"))return report(atoi(argv[2]));
    struct termios saved,raw;
    if(argc!=2||tcgetattr(0,&saved))return 1;
    raw=saved;cfmakeraw(&raw);
    if(tcsetattr(0,TCSANOW,&raw))return 1;
    FILE *log=fopen(argv[1],"w");
    if(!log)return 1;
    fprintf(log,"%llu\n",start);fflush(log);
    char flag[4096];
    snprintf(flag,sizeof(flag),"%s.go",argv[1]);
    for(int i=0;i<12000&&access(flag,F_OK);i++)usleep(10000);
    if(access(flag,F_OK))return 2;
    for(int i=0;i<100;i++){
        if(!sample(log,0))return 3;
        usleep(5000);
    }
    for(int i=0;i<600;i++){
        uint64_t frame=now();
        if(!sample(log,BURST_LINES))return 4;
        uint64_t elapsed=now()-frame;
        if(elapsed<8300000)usleep((8300000-elapsed)/1000);
    }
    fprintf(log,"done\n");fclose(log);
    tcsetattr(0,TCSANOW,&saved);
    sleep(15);
    return 0;
}
