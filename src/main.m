#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import "TerminalCore.h"
#import "MetalRenderer.h"
#import <QuartzCore/QuartzCore.h>
#import <Carbon/Carbon.h>
#import <math.h>
#import <util.h>
#import <sys/ioctl.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/resource.h>
#import <sys/un.h>
#import <sys/wait.h>
#import <sys/sysctl.h>
#import <CommonCrypto/CommonDigest.h>
#import <fcntl.h>
#import <signal.h>
#import <stdarg.h>
#import <libproc.h>
#import <poll.h>
#import <float.h>
#import <string.h>
#import <termios.h>

static const uint32_t TDefaultColor = 0xFFFFFFFFu;
static CFAbsoluteTime TProcessStartedAt;
static void TLog(NSString *format, ...);
static NSString *TCurrentVersion(void);
static NSString *TRuntimeArchitecture(void) {
#if defined(__arm64__)
    return @"arm64";
#elif defined(__x86_64__)
    return @"x86_64";
#else
    return @"unknown";
#endif
}
static BOOL TProcessIsTranslated(void) {int translated=0;size_t size=sizeof(translated);return sysctlbyname("sysctl.proc_translated",&translated,&size,NULL,0)==0&&translated==1;}
static NSDictionary *TFieldQualification(NSDictionary *evidence) {
    NSString *architecture=evidence[@"processArchitecture"]?:@"unknown";BOOL translated=[evidence[@"translated"] boolValue],appleSilicon=[architecture isEqual:@"arm64"]||translated,intel=[architecture isEqual:@"x86_64"]&&!translated;
    NSDictionary *gates=@{
      @"metalSessionHealthy":@([evidence[@"metalPanes"] unsignedIntegerValue]>0&&[evidence[@"quarantinedPanes"] unsignedIntegerValue]==0),
      @"multiDisplayObserved":@([evidence[@"maximumDisplayCount"] unsignedIntegerValue]>=2),
      @"displayHotPlugObserved":@([evidence[@"displayCountChanges"] unsignedIntegerValue]>0),
      @"backingScaleChangeObserved":@([evidence[@"observedBackingScaleChanges"] unsignedIntegerValue]>0),
      @"screenChangeObserved":@([evidence[@"observedScreenChanges"] unsignedIntegerValue]>0),
      @"wakeRecoveryObserved":@([evidence[@"wakeEvents"] unsignedIntegerValue]>0||[evidence[@"screenWakeEvents"] unsignedIntegerValue]>0),
      @"multipleRefreshRatesObserved":@([evidence[@"observedRefreshRateCount"] unsignedIntegerValue]>=2),
      @"appleSiliconNativeObserved":@(appleSilicon&&!translated),
      @"intelNativeObserved":@(intel),
      @"physicalVisualInspectionConfirmed":@NO
    };
    NSMutableArray *blockers=[NSMutableArray array];for(NSString *key in gates)if(![gates[key] boolValue])[blockers addObject:key];[blockers sortUsingSelector:@selector(compare:)];
    return @{@"scope":@"current-process-session",@"evidenceSource":evidence[@"evidenceSource"]?:@"observed-runtime-events",@"syntheticEvidenceAccepted":@NO,@"defaultChangeEligible":@(blockers.count==0),@"status":blockers.count?@"open":@"eligible",@"gates":gates,@"blockers":blockers};
}
#if TERMATICA_BENCHMARKS
static NSData *TCanonicalJSON(id object) {if(!object)return nil;return [NSJSONSerialization isValidJSONObject:object]?[NSJSONSerialization dataWithJSONObject:object options:NSJSONWritingSortedKeys error:nil]:nil;}
static NSString *TSHA256Hex(NSData *data) {if(!data)return nil;unsigned char digest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(data.bytes,(CC_LONG)data.length,digest);NSMutableString *hex=[NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH*2];for(NSUInteger index=0;index<CC_SHA256_DIGEST_LENGTH;index++)[hex appendFormat:@"%02x",digest[index]];return hex;}
static NSDictionary *TFieldCampaignPayload(NSDictionary *report) {
    NSDictionary *raw=[report[@"fieldEvidence"] isKindOfClass:NSDictionary.class]?report[@"fieldEvidence"]:@{};NSArray *keys=@[@"evidenceSource",@"fieldSessionIdentifier",@"sessionSeconds",@"processArchitecture",@"translated",@"minimumDisplayCount",@"maximumDisplayCount",@"observedDisplayCountCount",@"observedScaleCount",@"observedRefreshRateCount",@"displayParameterEvents",@"displayCountChanges",@"wakeEvents",@"screenWakeEvents",@"screenTransitionEvents",@"backingScaleEvents",@"observedScreenChanges",@"observedBackingScaleChanges",@"metalPanes",@"quarantinedPanes"];NSMutableDictionary *evidence=[NSMutableDictionary dictionary];for(NSString *key in keys)if(raw[key])evidence[key]=raw[key];NSDictionary *app=[report[@"app"] isKindOfClass:NSDictionary.class]?report[@"app"]:@{};
    return @{@"campaignSchemaVersion":@1,@"reportSchemaVersion":report[@"schemaVersion"]?:@0,@"generatedAt":report[@"generatedAt"]?:@"unknown",@"app":@{@"version":app[@"version"]?:@"unknown",@"build":app[@"build"]?:@"unknown"},@"fieldEvidence":evidence,@"fieldQualification":TFieldQualification(evidence),@"privacy":@{@"terminalContentIncluded":@NO,@"workingDirectoriesIncluded":@NO,@"configPathIncluded":@NO,@"displayNamesIncluded":@NO,@"machineIdentifierIncluded":@NO,@"ephemeralSessionIdentifierIncluded":@YES}};
}
static NSDictionary *TFieldCampaignEnvelope(NSDictionary *report) {NSDictionary *payload=TFieldCampaignPayload(report);NSString *digest=TSHA256Hex(TCanonicalJSON(payload));return @{@"format":@"termaticafield-campaign-report",@"integrity":@"sha256-canonical-json",@"authenticity":@"not-asserted",@"payload":payload,@"sha256":digest?:@""};}
static NSDictionary *TValidateFieldCampaignEnvelope(NSDictionary *envelope) {
    if(![envelope isKindOfClass:NSDictionary.class]||![envelope[@"format"] isEqual:@"termaticafield-campaign-report"]||![envelope[@"integrity"] isEqual:@"sha256-canonical-json"]||![envelope[@"authenticity"] isEqual:@"not-asserted"])return @{@"ok":@NO,@"error":@"invalid-envelope"};NSDictionary *payload=[envelope[@"payload"] isKindOfClass:NSDictionary.class]?envelope[@"payload"]:nil;NSString *expected=[envelope[@"sha256"] isKindOfClass:NSString.class]?envelope[@"sha256"]:@"",*actual=TSHA256Hex(TCanonicalJSON(payload));if(!payload||expected.length!=64||![expected isEqual:actual])return @{@"ok":@NO,@"error":@"digest-mismatch"};if([payload[@"campaignSchemaVersion"] unsignedIntegerValue]!=1||[payload[@"reportSchemaVersion"] unsignedIntegerValue]!=4)return @{@"ok":@NO,@"error":@"unsupported-schema"};NSDictionary *app=[payload[@"app"] isKindOfClass:NSDictionary.class]?payload[@"app"]:nil,*evidence=[payload[@"fieldEvidence"] isKindOfClass:NSDictionary.class]?payload[@"fieldEvidence"]:nil,*privacy=[payload[@"privacy"] isKindOfClass:NSDictionary.class]?payload[@"privacy"]:nil;if(!app||!evidence||!privacy||![app[@"version"] isKindOfClass:NSString.class]||![app[@"build"] isKindOfClass:NSString.class])return @{@"ok":@NO,@"error":@"invalid-payload"};if(![evidence[@"evidenceSource"] isEqual:@"observed-runtime-events"])return @{@"ok":@NO,@"error":@"non-observed-source"};NSString *session=[evidence[@"fieldSessionIdentifier"] isKindOfClass:NSString.class]?evidence[@"fieldSessionIdentifier"]:@"",*architecture=[evidence[@"processArchitecture"] isKindOfClass:NSString.class]?evidence[@"processArchitecture"]:@"";if(session.length<8||session.length>64)return @{@"ok":@NO,@"error":@"invalid-session-identifier"};if(![@[@"arm64",@"x86_64"] containsObject:architecture]||![evidence[@"translated"] isKindOfClass:NSNumber.class])return @{@"ok":@NO,@"error":@"invalid-architecture"};for(NSString *key in @[@"sessionSeconds",@"minimumDisplayCount",@"maximumDisplayCount",@"observedDisplayCountCount",@"observedScaleCount",@"observedRefreshRateCount",@"displayParameterEvents",@"displayCountChanges",@"wakeEvents",@"screenWakeEvents",@"screenTransitionEvents",@"backingScaleEvents",@"observedScreenChanges",@"observedBackingScaleChanges",@"metalPanes",@"quarantinedPanes"])if(![evidence[key] isKindOfClass:NSNumber.class]||[evidence[key] doubleValue]<0)return @{@"ok":@NO,@"error":@"invalid-evidence"};for(NSString *key in @[@"terminalContentIncluded",@"workingDirectoriesIncluded",@"configPathIncluded",@"displayNamesIncluded",@"machineIdentifierIncluded"])if(![privacy[key] isKindOfClass:NSNumber.class]||[privacy[key] boolValue])return @{@"ok":@NO,@"error":@"privacy-violation"};return @{@"ok":@YES,@"digest":actual,@"sessionIdentifier":session,@"payload":payload};
}
static NSDictionary *TAggregateFieldCampaignReports(NSArray<NSDictionary *> *envelopes) {
    NSMutableArray *accepted=[NSMutableArray array],*rejected=[NSMutableArray array];NSMutableSet *digests=[NSMutableSet set],*sessions=[NSMutableSet set];NSUInteger duplicates=0;for(NSUInteger index=0;index<envelopes.count;index++){NSDictionary *validated=TValidateFieldCampaignEnvelope(envelopes[index]);if(![validated[@"ok"] boolValue]){[rejected addObject:@{@"index":@(index),@"error":validated[@"error"]?:@"invalid"}];continue;}NSString *digest=validated[@"digest"],*session=validated[@"sessionIdentifier"];if([digests containsObject:digest]||[sessions containsObject:session]){duplicates++;continue;}[digests addObject:digest];[sessions addObject:session];[accepted addObject:validated[@"payload"]];}
    BOOL allHealthy=accepted.count>0,multiDisplay=NO,hotPlug=NO,scale=NO,screen=NO,wake=NO,refresh=NO,apple=NO,intel=NO;NSMutableSet *versions=[NSMutableSet set],*architectures=[NSMutableSet set];for(NSDictionary *payload in accepted){NSDictionary *evidence=payload[@"fieldEvidence"],*qualification=TFieldQualification(evidence),*gates=qualification[@"gates"];allHealthy&=[gates[@"metalSessionHealthy"] boolValue];multiDisplay|=[gates[@"multiDisplayObserved"] boolValue];hotPlug|=[gates[@"displayHotPlugObserved"] boolValue];scale|=[gates[@"backingScaleChangeObserved"] boolValue];screen|=[gates[@"screenChangeObserved"] boolValue];wake|=[gates[@"wakeRecoveryObserved"] boolValue];refresh|=[gates[@"multipleRefreshRatesObserved"] boolValue];apple|=[gates[@"appleSiliconNativeObserved"] boolValue];intel|=[gates[@"intelNativeObserved"] boolValue];[versions addObject:payload[@"app"][@"version"]?:@"unknown"];[architectures addObject:evidence[@"processArchitecture"]?:@"unknown"];}NSDictionary *gates=@{@"allAcceptedMetalSessionsHealthy":@(allHealthy),@"multiDisplayObserved":@(multiDisplay),@"displayHotPlugObserved":@(hotPlug),@"backingScaleChangeObserved":@(scale),@"screenChangeObserved":@(screen),@"wakeRecoveryObserved":@(wake),@"multipleRefreshRatesObserved":@(refresh),@"appleSiliconNativeObserved":@(apple),@"intelNativeObserved":@(intel),@"physicalVisualInspectionConfirmed":@NO};NSMutableArray *blockers=[NSMutableArray array];for(NSString *key in gates)if(![gates[key] boolValue])[blockers addObject:key];[blockers sortUsingSelector:@selector(compare:)];return @{@"campaignSchemaVersion":@1,@"scope":@"validated-exported-reports",@"integrity":@"sha256-canonical-json",@"authenticity":@"not-asserted",@"inputReports":@(envelopes.count),@"acceptedReports":@(accepted.count),@"duplicateReports":@(duplicates),@"rejectedReports":rejected,@"appVersions":[versions.allObjects sortedArrayUsingSelector:@selector(compare:)],@"architectures":[architectures.allObjects sortedArrayUsingSelector:@selector(compare:)],@"gates":gates,@"blockers":blockers,@"fieldEvidenceComplete":@(blockers.count==1&&[blockers.firstObject isEqual:@"physicalVisualInspectionConfirmed"]),@"defaultRendererChangeEligible":@NO,@"defaultRenderer":@"appkit",@"operatorReviewRequired":@YES};
}
#endif
static NSString *TShellQuotedPath(NSString *path) {
    if(!path.length)return @"''";
    return [NSString stringWithFormat:@"'%@'",[path stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
}
static uint32_t TDECSpecialGraphics(uint8_t byte) {
    static const uint32_t map[31]={0x25C6,0x2592,0x2409,0x240C,0x240D,0x240A,0x00B0,0x00B1,0x2424,0x240B,0x2518,0x2510,0x250C,0x2514,0x253C,0x23BA,0x23BB,0x2500,0x23BC,0x23BD,0x251C,0x2524,0x2534,0x252C,0x2502,0x2264,0x2265,0x03C0,0x2260,0x00A3,0x00B7};
    return byte>=0x60&&byte<=0x7E?map[byte-0x60]:byte;
}

static NSString *TConfigDirectoryPath(void) {
    const char *override = getenv("TERMATICA_CONFIG_DIR");
    if (override && *override) return [[NSString stringWithUTF8String:override] stringByExpandingTildeInPath];
    return [@"~/.config/termatica" stringByExpandingTildeInPath];
}

static NSString *TCLISocketPath(void) {const char *path=TConfigDirectoryPath().stringByStandardizingPath.fileSystemRepresentation;uint32_t hash=2166136261u;for(const unsigned char *byte=(const unsigned char *)path;*byte;byte++)hash=(hash^*byte)*16777619u;return [NSString stringWithFormat:@"/tmp/termatica-%u-%08x.sock",getuid(),hash];}

static NSString *TEnsureDirectory(NSString *name) {
    NSString *path = name.length ? [TConfigDirectoryPath() stringByAppendingPathComponent:name] : TConfigDirectoryPath();
    [NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil];
    return path;
}
static BOOL TConfigBool(id value,BOOL fallback) {
    if([value isKindOfClass:NSNumber.class])return [value boolValue];
    if([value isKindOfClass:NSString.class]){
        NSString *token=[value lowercaseString];
        if([@[@"on",@"true",@"yes",@"1"] containsObject:token])return YES;
        if([@[@"off",@"false",@"no",@"0"] containsObject:token])return NO;
    }
    return fallback;
}
static NSString *TConfigToggle(BOOL enabled) {return enabled?@"on":@"off";}
static void TNormalizeConfigToggles(NSMutableDictionary *dictionary) {
    NSDictionary<NSString *,NSArray<NSString *> *> *groups=@{
        @"appearance":@[@"blur"],
        @"tabs":@[@"animations",@"autoHide",@"hyprlandBlur"],
        @"system":@[@"pasteProtection",@"secureKeyboard",@"shellIntegration"],
        @"updates":@[@"checkOnLaunch"]
    };
    for(NSString *group in groups){
        NSDictionary *raw=[dictionary[group] isKindOfClass:NSDictionary.class]?dictionary[group]:@{};NSMutableDictionary *values=[raw mutableCopy];
        for(NSString *key in groups[group])if(values[key]&&![values[key] isEqual:@"theme"])values[key]=TConfigToggle(TConfigBool(values[key],NO));
        if([group isEqual:@"system"]){[values removeObjectForKey:@"restoreSession"];[values removeObjectForKey:@"saveScreenContent"];}
        dictionary[group]=values;
    }
    NSDictionary *rawPlugins=[dictionary[@"plugins"] isKindOfClass:NSDictionary.class]?dictionary[@"plugins"]:@{};NSMutableDictionary *plugins=[rawPlugins mutableCopy];
    for(NSString *identifier in plugins.allKeys)plugins[identifier]=TConfigToggle(TConfigBool(plugins[identifier],NO));
    dictionary[@"plugins"]=plugins;
    [dictionary removeObjectForKey:@"session"];
    [dictionary removeObjectForKey:@"skeleterm"];
}
static void TRemoveLegacyTerminalState(void) {
    NSFileManager *fm=NSFileManager.defaultManager;NSString *root=TConfigDirectoryPath();
    for(NSString *name in @[@"session.json",@"screens"]){NSString *path=[root stringByAppendingPathComponent:name];if([fm fileExistsAtPath:path]&&![fm removeItemAtPath:path error:nil])TLog(@"could not remove legacy terminal state at %@",path);}
}

static void TOpenPath(NSString *path) {
    if (!path.length) return;
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/open"];
    task.arguments = @[path];
    [task launchAndReturnError:nil];
}

static BOOL TSafeIdentifier(NSString *value) {
    if (![value isKindOfClass:NSString.class] || value.length < 1 || value.length > 64) return NO;
    NSCharacterSet *allowed=[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"];
    return [value rangeOfCharacterFromSet:allowed.invertedSet].location==NSNotFound;
}

static NSString *TConfigProfilesPath(void) {return [TConfigDirectoryPath() stringByAppendingPathComponent:@"configs"];}
static NSString *TConfigSelectionPath(void) {return [TConfigDirectoryPath() stringByAppendingPathComponent:@"current"];}
static NSString *TLegacyConfigPath(void) {return [TConfigDirectoryPath() stringByAppendingPathComponent:@"config.json"];}
static NSString *TConfigFilename(NSString *input) {
    if(![input isKindOfClass:NSString.class])return nil;NSString *name=[input stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];if([name.pathExtension.lowercaseString isEqual:@"json"])name=name.stringByDeletingPathExtension;if(!TSafeIdentifier(name)||[name isEqual:@"session"]||[name isEqual:@"config"])return nil;return [name stringByAppendingPathExtension:@"json"];
}
static NSString *TCanonicalConfigPath(NSString *filename) {NSString *valid=TConfigFilename(filename);return valid?[TConfigProfilesPath() stringByAppendingPathComponent:valid]:nil;}
static NSString *TReadSelectedConfigFilename(void) {
    NSString *value=[NSString stringWithContentsOfFile:TConfigSelectionPath() encoding:NSUTF8StringEncoding error:nil];return TConfigFilename(value);
}
static NSString *TActiveConfigFingerprint(void) {
    NSString *selected=TReadSelectedConfigFilename()?:@"";NSData *data=[NSData dataWithContentsOfFile:TCanonicalConfigPath(selected)]?:NSData.data;unsigned char digest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(data.bytes,(CC_LONG)data.length,digest);NSMutableString *hex=[NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH*2];for(NSUInteger index=0;index<CC_SHA256_DIGEST_LENGTH;index++)[hex appendFormat:@"%02x",digest[index]];return [NSString stringWithFormat:@"%@:%@",selected,hex];
}
static BOOL TWriteSelectedConfigFilename(NSString *filename,NSError **error) {
    NSString *valid=TConfigFilename(filename);if(!valid){if(error)*error=[NSError errorWithDomain:@"TermaticaConfig" code:1 userInfo:@{NSLocalizedDescriptionKey:@"invalid config filename"}];return NO;}NSData *data=[[valid stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];BOOL ok=[data writeToFile:TConfigSelectionPath() options:NSDataWritingAtomic error:error];if(ok)[NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions:@0600} ofItemAtPath:TConfigSelectionPath() error:nil];return ok;
}
static NSDictionary *TReadJSONDictionaryAtPath(NSString *path) {
    NSData *data=[NSData dataWithContentsOfFile:path];id value=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;return [value isKindOfClass:NSDictionary.class]?value:nil;
}
static BOOL TWriteJSONDictionary(NSDictionary *dictionary,NSString *path,NSError **error);

static BOOL TRemoveOwnedSocket(NSString *path) {
    struct stat info={0};if(lstat(path.fileSystemRepresentation,&info)<0)return errno==ENOENT;
    if(!S_ISSOCK(info.st_mode)||info.st_uid!=getuid())return NO;
    return unlink(path.fileSystemRepresentation)==0;
}

static BOOL TSafeExtensionExecutable(NSString *root,NSString *entry) {
    if(![entry isKindOfClass:NSString.class]||!entry.length||entry.length>256||entry.isAbsolutePath)return NO;
    NSString *base=root.stringByStandardizingPath.stringByResolvingSymlinksInPath;
    NSString *path=[[root stringByAppendingPathComponent:entry] stringByStandardizingPath].stringByResolvingSymlinksInPath;
    if(![path hasPrefix:[base stringByAppendingString:@"/"]])return NO;
    struct stat info={0};if(stat(path.fileSystemRepresentation,&info)<0||!S_ISREG(info.st_mode)||info.st_uid!=getuid()||(info.st_mode&0022))return NO;
    return access(path.fileSystemRepresentation,X_OK)==0;
}

static void TLog(NSString *format, ...) {
    if (!getenv("TERMATICA_VERBOSE")) return;
    va_list args; va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    fprintf(stderr, "[Termatica +%.2fms] %s\n", TProcessStartedAt?(CFAbsoluteTimeGetCurrent()-TProcessStartedAt)*1000.0:0, message.UTF8String);
}

static NSColor *THexColor(NSString *value, NSColor *fallback) {
    if (![value isKindOfClass:NSString.class]) return fallback;
    NSString *s = [value stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if (s.length != 6 && s.length != 8) return fallback;
    unsigned int rgba = 0;
    if (![[NSScanner scannerWithString:s] scanHexInt:&rgba]) return fallback;
    if (s.length == 6) rgba = (rgba << 8) | 0xFF;
    return [NSColor colorWithSRGBRed:((rgba >> 24) & 255) / 255.0
                               green:((rgba >> 16) & 255) / 255.0
                                blue:((rgba >> 8) & 255) / 255.0
                               alpha:(rgba & 255) / 255.0];
}

static id TResolveThemeValue(id configured,id themed) {
    return [configured isKindOfClass:NSString.class]&&[configured isEqual:@"theme"]?themed:(configured?:themed);
}

static uint32_t TRGB(NSColor *color) {
    NSColor *c = [color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (!c) return 0;
    return ((uint32_t)lrint(c.redComponent * 255) << 16) |
           ((uint32_t)lrint(c.greenComponent * 255) << 8) |
           (uint32_t)lrint(c.blueComponent * 255);
}

static NSColor *TColor(uint32_t rgb) {
    static NSCache<NSNumber *,NSColor *> *cache;static dispatch_once_t once;dispatch_once(&once,^{cache=[NSCache new];cache.countLimit=256;});NSNumber *key=@(rgb);NSColor *color=[cache objectForKey:key];if(!color){color=[NSColor colorWithSRGBRed:((rgb >> 16) & 255) / 255.0 green:((rgb >> 8) & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:1];[cache setObject:color forKey:key];}return color;
}
static NSString *TOSCColor(NSColor *color) {NSColor *c=[color colorUsingColorSpace:NSColorSpace.sRGBColorSpace]?:NSColor.whiteColor;return [NSString stringWithFormat:@"rgb:%04x/%04x/%04x",(unsigned)lrint(c.redComponent*65535),(unsigned)lrint(c.greenComponent*65535),(unsigned)lrint(c.blueComponent*65535)];}
static BOOL TParseOSCColor(NSString *value,uint32_t *result){if([value hasPrefix:@"#"]&&(value.length==7||value.length==13)){unsigned long long raw=0;NSScanner *scanner=[NSScanner scannerWithString:[value substringFromIndex:1]];if(![scanner scanHexLongLong:&raw])return NO;if(value.length==7)*result=(uint32_t)raw;else *result=(uint32_t)((((raw>>32)&0xFFFF)>>8)<<16)|((uint32_t)(((raw>>16)&0xFFFF)>>8)<<8)|(uint32_t)((raw&0xFFFF)>>8);return YES;}if([value hasPrefix:@"rgb:"]){NSArray *parts=[[value substringFromIndex:4] componentsSeparatedByString:@"/"];if(parts.count!=3)return NO;uint32_t rgb=0;for(NSString *part in parts){unsigned valuePart=0;if(![[NSScanner scannerWithString:part] scanHexInt:&valuePart])return NO;NSUInteger digits=part.length;unsigned maxValue=digits>=4?0xFFFF:(digits==3?0xFFF:(digits==2?0xFF:0xF));rgb=(rgb<<8)|(uint32_t)lrint((double)valuePart*255.0/MAX(1,maxValue));}*result=rgb;return YES;}return NO;}

static NSArray<NSString *> *TStandardPaletteHex(void) {return @[@"#1B1D23",@"#E06C75",@"#98C379",@"#E5C07B",@"#61AFEF",@"#C678DD",@"#56B6C2",@"#D7DAE0",@"#5C6370",@"#F07178",@"#AAD94C",@"#FFB454",@"#59C2FF",@"#D2A6FF",@"#95E6CB",@"#EEF1F5"];}

@interface TConfig : NSObject {
@public
    CGFloat initialWindowWidth,initialWindowHeight,minimumWindowWidth,minimumWindowHeight,windowCornerRadius,tileCornerRadius;
    BOOL windowShadow;
    CGFloat tabRailMargin,tabRailCornerRadius,tabButtonCornerRadius,tabButtonFontSize,tabButtonInset,tabMinimumHeight,tabMaximumHeight,tabSelectedOpacity,tabHoverOpacity,tabRailOpacity,tabRailBlurOpacity,tabEdgeOpacity,tabCollapsedPeek;
    CGFloat cursorThickness,cursorBlockOpacity,cursorInactiveOpacity,scrollbarWidth,scrollbarMargin,scrollbarMinimumThumb,scrollbarOpacity,scanlineSpacing,scanlineThickness;
    NSUInteger vignetteLayers;
    BOOL launchMotion, tabMotion, splitMotion;
    CGFloat searchOverlayWidth,searchOverlayHeight,searchOverlayCornerRadius,launchAnimationDuration,terminalAnimationDuration,layoutAnimationDuration;
    BOOL _hasLoadedConfiguration;
}
@property NSString *path;
@property NSString *shell;
@property NSArray<NSString *> *shellArguments;
@property NSString *fontName;
@property NSArray<NSString *> *fontFeatures;
@property CGFloat fontSize;
@property CGFloat padding;
@property NSUInteger scrollback;
@property BOOL hyprlandLayout;
@property NSDictionary<NSString *,id> *pluginStates;
@property CGFloat tabRailWidth;
@property BOOL tabAnimations;
@property CGFloat animationSpeed;
@property CGFloat tileGap;
@property CGFloat screenInset;
@property BOOL hyprlandBlur;
@property BOOL tabAutoHide;
@property CGFloat tabHideDelay;
@property CGFloat backgroundOpacity;
@property CGFloat windowOpacity;
@property CGFloat glow;
@property CGFloat scanlines;
@property CGFloat vignette;
@property BOOL blur;
@property BOOL topBar;
@property NSString *blurMaterial;
@property NSString *cursorStyle;
@property NSString *renderer;
@property BOOL adaptivePresentation, immediatePresentation, adaptiveOutput;
@property NSDictionary *keybindings;
@property NSString *themeName;
@property NSColor *background;
@property NSColor *foreground;
@property NSColor *cursor;
@property NSColor *accent;
@property NSColor *panel;
@property NSColor *muted;
@property NSColor *selection;
@property NSArray<NSColor *> *palette;
@property BOOL colorizePlainText;
@property NSArray<NSColor *> *plainTextPalette;
@property BOOL unicodeRendering;
@property BOOL oscIntegration;
@property BOOL updateCheckOnLaunch;
@property NSString *updateRepository;
@property BOOL pasteProtection;
@property NSString *clipboardRead;
@property NSString *clipboardWrite;
@property NSString *bellStyle;
@property BOOL secureKeyboard;
@property BOOL shellIntegration;
- (void)reload;
- (void)ensureEditableFile;
- (NSMutableDictionary *)normalizedDictionary:(NSDictionary *)source configName:(NSString *)configName;
- (NSArray<NSString *> *)installedThemeNames;
- (void)useThemeNamed:(NSString *)name;
- (BOOL)isPluginInstalled:(NSString *)identifier;
- (BOOL)isPluginEnabled:(NSString *)identifier;
- (void)setPlugin:(NSString *)identifier enabled:(BOOL)enabled;
@end

@implementation TConfig
- (instancetype)init {
    if ((self = [super init])) {
        TRemoveLegacyTerminalState();
        _path = TCanonicalConfigPath(@"default.json");
        [self ensureEditableFile];
        [self reload];
    }
    return self;
}
- (NSDictionary *)defaults {
    static NSDictionary *base;static dispatch_once_t once;dispatch_once(&once,^{
        NSString *json=@"{\"shell\":\"/bin/zsh\",\"shellArguments\":[\"-l\"],\"fontName\":\"SF Mono\",\"fontFeatures\":[],\"fontSize\":11,\"padding\":12,\"scrollback\":60000,\"theme\":\"ghost-glass\",\"themeOptions\":[\"ghost-glass\",\"green-screen\",\"terminal-default\",\"amber-crt\"],\"textColorMode\":\"ansi\","
        "\"plugins\":{\"hello\":\"off\",\"pi-bridge\":\"off\",\"editor-deck\":\"off\",\"vim-control\":\"off\",\"neovim-control\":\"off\",\"emacs-control\":\"off\",\"nano-control\":\"off\",\"micro-control\":\"off\",\"helix-control\":\"off\",\"hidden-path\":\"on\",\"hyprland-layout\":\"on\",\"unicode-rendering\":\"on\",\"osc-integration\":\"on\",\"borderless-window\":\"on\"},"
        "\"appearance\":{\"backgroundOpacity\":\"theme\",\"windowOpacity\":0.90000000000000024,\"blur\":\"on\",\"blurMaterial\":\"hud\",\"glow\":\"theme\",\"scanlines\":\"theme\",\"vignette\":\"theme\",\"cursorStyle\":\"theme\",\"renderer\":\"appkit\",\"metalPresentation\":\"adaptive\",\"adaptiveOutput\":\"on\"},"
        "\"colors\":{\"background\":\"theme\",\"foreground\":\"theme\",\"cursor\":\"theme\",\"accent\":\"theme\",\"panel\":\"theme\",\"muted\":\"theme\",\"selection\":\"theme\",\"palette\":\"theme\"},"
        "\"window\":{\"initialWidth\":580,\"initialHeight\":350,\"minimumWidth\":480,\"minimumHeight\":280,\"cornerRadius\":14,\"tileCornerRadius\":14,\"shadow\":\"off\"},"
        "\"tabs\":{\"railWidth\":34,\"animations\":\"on\",\"animationSpeed\":1.35,\"autoHide\":\"on\",\"hideDelay\":5,\"tileGap\":10,\"screenInset\":18,\"hyprlandBlur\":\"theme\",\"railMargin\":8,\"railCornerRadius\":11,\"buttonCornerRadius\":8,\"buttonFontSize\":11,\"buttonInset\":4,\"minimumHeight\":20,\"maximumHeight\":28,\"selectedOpacity\":0.22,\"hoverOpacity\":0.68,\"railOpacity\":0.96,\"railBlurOpacity\":0.26,\"edgeOpacity\":0.58,\"collapsedPeek\":7},"
        "\"terminalUI\":{\"cursorThickness\":2,\"cursorBlockOpacity\":0.42,\"cursorInactiveOpacity\":0.20,\"scrollbarWidth\":2.5,\"scrollbarMargin\":5,\"scrollbarMinimumThumb\":24,\"scrollbarOpacity\":0.42,\"scanlineSpacing\":4,\"scanlineThickness\":1,\"vignetteLayers\":6,\"searchWidth\":340,\"searchHeight\":28,\"searchCornerRadius\":6},"
        "\"motion\":{\"launchAnimations\":true,\"tabAnimations\":true,\"splitAnimations\":true,\"launchDuration\":0.30,\"terminalDuration\":0.18,\"layoutDuration\":0.12},\"system\":{\"pasteProtection\":\"off\",\"secureKeyboard\":\"on\",\"shellIntegration\":\"on\",\"clipboardRead\":\"ask\",\"clipboardWrite\":\"allow\",\"bellStyle\":\"sound\"},\"updates\":{\"checkOnLaunch\":\"on\",\"repository\":\"sebastianmiletic/termatica\"},"
        "\"keybindings\":{\"openConfig\":\"cmd+,\",\"newWindow\":\"cmd+n\",\"newTab\":\"cmd+t\",\"newVerticalTab\":\"cmd+shift+t\",\"closeTab\":\"cmd+w\",\"clearTerminal\":\"cmd+k\",\"searchScrollback\":\"cmd+shift+f\",\"splitHorizontal\":\"cmd+d\",\"splitVertical\":\"cmd+shift+d\",\"nextSplit\":\"cmd+]\",\"previousSplit\":\"cmd+[\",\"previousPrompt\":\"cmd+shift+p\",\"nextPrompt\":\"cmd+option+p\",\"reload\":\"cmd+r\",\"copy\":\"cmd+c\",\"paste\":\"cmd+v\",\"selectAll\":\"cmd+a\",\"zoomIn\":\"cmd+plus\",\"zoomOut\":\"cmd+-\",\"zoomReset\":\"cmd+0\"}}";
        id parsed=[NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];base=[parsed isKindOfClass:NSDictionary.class]?parsed:@{};
    });return [base mutableCopy];
}
- (NSDictionary *)fallbackTheme {
    return @{@"background":@"#101216",@"foreground":@"#D8DEE9",@"cursor":@"#EEF1F5",@"accent":@"#7AA2F7",@"panel":@"#151820",@"muted":@"#6B7280",@"selection":@"#2B3445",@"appearance":@{@"backgroundOpacity":@1,@"windowOpacity":@1,@"blur":@NO,@"glow":@0,@"scanlines":@0,@"vignette":@0,@"cursorStyle":@"block"},@"palette":TStandardPaletteHex()};
}
- (NSDictionary *)themeNamed:(NSString *)name {
    if (!name.length) return nil;
    NSArray *roots=@[[TConfigDirectoryPath() stringByAppendingPathComponent:@"themes"],
                     [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Themes"]];
    for(NSString *root in roots){NSData *data=[NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"json"]]];if(!data)continue;id value=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];if([value isKindOfClass:NSDictionary.class])return value;}
    return nil;
}
- (void)reload {
    NSDictionary *d = [self defaults];
    NSDictionary *user = @{};
    NSData *data = [NSData dataWithContentsOfFile:self.path];
    if (data) {
        NSError *parseError=nil;id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:&parseError];
        if ([parsed isKindOfClass:NSDictionary.class]) {
            user = parsed;
            NSMutableDictionary *merged = [d mutableCopy];
            [merged addEntriesFromDictionary:parsed];
            d = merged;
        } else if(_hasLoadedConfiguration) {
            TLog(@"config reload rejected invalid JSON at %@: %@",self.path,parseError.localizedDescription?:@"root must be a JSON object");
            return;
        }
    }
    self.shell = [d[@"shell"] isKindOfClass:NSString.class] ? d[@"shell"] : @"/bin/zsh";
    self.shellArguments = [d[@"shellArguments"] isKindOfClass:NSArray.class] ? d[@"shellArguments"] : @[@"-l"];
    self.fontName = [d[@"fontName"] isKindOfClass:NSString.class] ? d[@"fontName"] : @"Monaco";
    self.fontFeatures = [d[@"fontFeatures"] isKindOfClass:NSArray.class] ? d[@"fontFeatures"] : @[];
    self.fontSize = MAX(8, MIN(48, [d[@"fontSize"] doubleValue] ?: 11));
    self.padding = MAX(0, MIN(40, [d[@"padding"] doubleValue]));
    self.scrollback = MAX(100, MIN(100000, [d[@"scrollback"] unsignedIntegerValue] ?: 2000));
    
    NSDictionary *system=[d[@"system"] isKindOfClass:NSDictionary.class]?d[@"system"]:@{};self.pasteProtection=TConfigBool(system[@"pasteProtection"],NO);self.secureKeyboard=TConfigBool(system[@"secureKeyboard"],YES);self.shellIntegration=TConfigBool(system[@"shellIntegration"],YES);self.clipboardRead=[@[@"ask",@"allow",@"deny"] containsObject:system[@"clipboardRead"]]?system[@"clipboardRead"]:@"ask";self.clipboardWrite=[@[@"ask",@"allow",@"deny"] containsObject:system[@"clipboardWrite"]]?system[@"clipboardWrite"]:@"allow";self.bellStyle=[@[@"sound",@"visual",@"both",@"none"] containsObject:system[@"bellStyle"]]?system[@"bellStyle"]:@"sound";
    NSDictionary *updates=[d[@"updates"] isKindOfClass:NSDictionary.class]?d[@"updates"]:@{};self.updateCheckOnLaunch=TConfigBool(updates[@"checkOnLaunch"],YES);self.updateRepository=[updates[@"repository"] isKindOfClass:NSString.class]?updates[@"repository"]:@"sebastianmiletic/termatica";
    self.pluginStates=[d[@"plugins"] isKindOfClass:NSDictionary.class]?d[@"plugins"]:@{};
    self.unicodeRendering=[self isPluginEnabled:@"unicode-rendering"];
    self.oscIntegration=[self isPluginEnabled:@"osc-integration"];
    self.hyprlandLayout=[self isPluginEnabled:@"hyprland-layout"];
    NSDictionary *window=[d[@"window"] isKindOfClass:NSDictionary.class]?d[@"window"]:@{};self->initialWindowWidth=MAX(320,MIN(3840,[window[@"initialWidth"] doubleValue]?:580));self->initialWindowHeight=MAX(200,MIN(2160,[window[@"initialHeight"] doubleValue]?:350));self->minimumWindowWidth=MAX(240,MIN(1920,[window[@"minimumWidth"] doubleValue]?:480));self->minimumWindowHeight=MAX(160,MIN(1080,[window[@"minimumHeight"] doubleValue]?:280));self->windowCornerRadius=MAX(0,MIN(64,[window[@"cornerRadius"] doubleValue]?:14));self->tileCornerRadius=MAX(0,MIN(64,[window[@"tileCornerRadius"] doubleValue]?:14));self->windowShadow=TConfigBool(window[@"shadow"],NO);
    NSDictionary *tabs=[d[@"tabs"] isKindOfClass:NSDictionary.class]?d[@"tabs"]:@{};self.tabRailWidth=MAX(20,MIN(120,[tabs[@"railWidth"] doubleValue]?:34));self.tabAnimations=TConfigBool(tabs[@"animations"],YES);self.animationSpeed=MAX(0.25,MIN(4,[tabs[@"animationSpeed"] doubleValue]?:1.35));self.tabAutoHide=TConfigBool(tabs[@"autoHide"],YES);self.tabHideDelay=MAX(1,MIN(30,[tabs[@"hideDelay"] doubleValue]?:5));self.tileGap=MAX(0,MIN(48,[tabs[@"tileGap"] doubleValue]?:10));self.screenInset=MAX(0,MIN(120,[tabs[@"screenInset"] doubleValue]?:18));self.hyprlandBlur=TConfigBool(tabs[@"hyprlandBlur"],NO);self->tabRailMargin=MAX(0,MIN(48,[tabs[@"railMargin"] doubleValue]?:8));self->tabRailCornerRadius=MAX(0,MIN(48,[tabs[@"railCornerRadius"] doubleValue]?:11));self->tabButtonCornerRadius=MAX(0,MIN(32,[tabs[@"buttonCornerRadius"] doubleValue]?:8));self->tabButtonFontSize=MAX(8,MIN(28,[tabs[@"buttonFontSize"] doubleValue]?:11));self->tabButtonInset=MAX(0,MIN(16,[tabs[@"buttonInset"] doubleValue]?:4));self->tabMinimumHeight=MAX(12,MIN(64,[tabs[@"minimumHeight"] doubleValue]?:20));self->tabMaximumHeight=MAX(self->tabMinimumHeight,MIN(96,[tabs[@"maximumHeight"] doubleValue]?:28));self->tabSelectedOpacity=MAX(0,MIN(1,[tabs[@"selectedOpacity"] doubleValue]?:0.22));self->tabHoverOpacity=MAX(0,MIN(1,[tabs[@"hoverOpacity"] doubleValue]?:0.68));self->tabRailOpacity=MAX(0,MIN(1,[tabs[@"railOpacity"] doubleValue]?:0.96));self->tabRailBlurOpacity=MAX(0,MIN(1,[tabs[@"railBlurOpacity"] doubleValue]?:0.26));self->tabEdgeOpacity=MAX(0,MIN(1,[tabs[@"edgeOpacity"] doubleValue]?:0.58));self->tabCollapsedPeek=MAX(0,MIN(24,[tabs[@"collapsedPeek"] doubleValue]?:7));
    NSDictionary *terminalUI=[d[@"terminalUI"] isKindOfClass:NSDictionary.class]?d[@"terminalUI"]:@{};self->cursorThickness=MAX(1,MIN(8,[terminalUI[@"cursorThickness"] doubleValue]?:2));self->cursorBlockOpacity=MAX(0.05,MIN(1,[terminalUI[@"cursorBlockOpacity"] doubleValue]?:0.42));self->cursorInactiveOpacity=MAX(0.02,MIN(1,[terminalUI[@"cursorInactiveOpacity"] doubleValue]?:0.20));self->scrollbarWidth=MAX(1,MIN(16,[terminalUI[@"scrollbarWidth"] doubleValue]?:2.5));self->scrollbarMargin=MAX(0,MIN(32,[terminalUI[@"scrollbarMargin"] doubleValue]?:5));self->scrollbarMinimumThumb=MAX(4,MIN(160,[terminalUI[@"scrollbarMinimumThumb"] doubleValue]?:24));self->scrollbarOpacity=MAX(0.05,MIN(1,[terminalUI[@"scrollbarOpacity"] doubleValue]?:0.42));self->scanlineSpacing=MAX(1,MIN(16,[terminalUI[@"scanlineSpacing"] doubleValue]?:4));self->scanlineThickness=MAX(1,MIN(self->scanlineSpacing,[terminalUI[@"scanlineThickness"] doubleValue]?:1));self->vignetteLayers=MAX(1,MIN((NSUInteger)24,[terminalUI[@"vignetteLayers"] unsignedIntegerValue]?:6));self->searchOverlayWidth=MAX(180,MIN(800,[terminalUI[@"searchWidth"] doubleValue]?:340));self->searchOverlayHeight=MAX(24,MIN(80,[terminalUI[@"searchHeight"] doubleValue]?:28));self->searchOverlayCornerRadius=MAX(0,MIN(32,[terminalUI[@"searchCornerRadius"] doubleValue]?:6));
    NSDictionary *motion=[d[@"motion"] isKindOfClass:NSDictionary.class]?d[@"motion"]:@{};self->launchMotion=TConfigBool(motion[@"launchAnimations"],YES);
    self->tabMotion=TConfigBool(motion[@"tabAnimations"],YES);
    self->splitMotion=TConfigBool(motion[@"splitAnimations"],YES);
    self->launchAnimationDuration=MAX(0.05,MIN(2,[motion[@"launchDuration"] doubleValue]?:0.30));self->terminalAnimationDuration=MAX(0.05,MIN(2,[motion[@"terminalDuration"] doubleValue]?:0.18));self->layoutAnimationDuration=MAX(0.03,MIN(1,[motion[@"layoutDuration"] doubleValue]?:0.12));
    id rawTheme=d[@"theme"];self.themeName=[rawTheme isKindOfClass:NSString.class]?rawTheme:@"custom";
    NSDictionary *theme=[rawTheme isKindOfClass:NSDictionary.class]?rawTheme:[self themeNamed:self.themeName];if(!theme)theme=[self fallbackTheme];
    NSDictionary *themeAppearance=[theme[@"appearance"] isKindOfClass:NSDictionary.class]?theme[@"appearance"]:@{};
    NSMutableDictionary *appearance=[themeAppearance mutableCopy];
    NSDictionary *configAppearance=[d[@"appearance"] isKindOfClass:NSDictionary.class]?d[@"appearance"]:@{};for(NSString *key in configAppearance){id value=configAppearance[key];if(![value isKindOfClass:NSString.class]||![value isEqual:@"theme"])appearance[key]=value;}
    NSDictionary *userTabs=[user[@"tabs"] isKindOfClass:NSDictionary.class]?user[@"tabs"]:@{};id configuredHyprlandBlur=userTabs[@"hyprlandBlur"];if((!configuredHyprlandBlur||[configuredHyprlandBlur isEqual:@"theme"])&&appearance[@"hyprlandBlur"])self.hyprlandBlur=TConfigBool(appearance[@"hyprlandBlur"],NO);
    self.backgroundOpacity=MAX(0.08,MIN(1.0,appearance[@"backgroundOpacity"]?[appearance[@"backgroundOpacity"] doubleValue]:0.90));
    self.windowOpacity=MAX(0.20,MIN(1.0,appearance[@"windowOpacity"]?[appearance[@"windowOpacity"] doubleValue]:1.0));
    self.blur=TConfigBool(appearance[@"blur"],YES);
    self.topBar=![self isPluginEnabled:@"borderless-window"];
    self.blurMaterial=[appearance[@"blurMaterial"] isKindOfClass:NSString.class]?appearance[@"blurMaterial"]:@"hud";
    self.glow=MAX(0,MIN(1,[appearance[@"glow"] doubleValue]));self.scanlines=MAX(0,MIN(1,[appearance[@"scanlines"] doubleValue]));self.vignette=MAX(0,MIN(1,[appearance[@"vignette"] doubleValue]));
    self.cursorStyle=[appearance[@"cursorStyle"] isKindOfClass:NSString.class]?appearance[@"cursorStyle"]:@"block";
    self.adaptiveOutput=TConfigBool(appearance[@"adaptiveOutput"],YES);
    self.immediatePresentation=[appearance[@"metalPresentation"] isEqual:@"immediate"];
    self.adaptivePresentation=!self.immediatePresentation&&![appearance[@"metalPresentation"] isEqual:@"synchronized"];
    self.renderer=[@[@"appkit",@"metal"] containsObject:appearance[@"renderer"]]?appearance[@"renderer"]:@"appkit";
    NSMutableDictionary *bindings=[[[self defaults] objectForKey:@"keybindings"] mutableCopy];if([d[@"keybindings"] isKindOfClass:NSDictionary.class])[bindings addEntriesFromDictionary:d[@"keybindings"]];self.keybindings=bindings;
    NSDictionary *colorOverrides=[d[@"colors"] isKindOfClass:NSDictionary.class]?d[@"colors"]:@{};
    self.background = [THexColor(TResolveThemeValue(colorOverrides[@"background"],theme[@"background"]), THexColor(@"#101216", NSColor.blackColor)) colorWithAlphaComponent:self.backgroundOpacity];
    self.foreground = THexColor(TResolveThemeValue(colorOverrides[@"foreground"],theme[@"foreground"]), THexColor(@"#D8DEE9", NSColor.textColor));
    self.cursor = THexColor(TResolveThemeValue(colorOverrides[@"cursor"],theme[@"cursor"]), THexColor(@"#EEF1F5", NSColor.textColor));
    self.accent = THexColor(TResolveThemeValue(colorOverrides[@"accent"],theme[@"accent"]), self.cursor);
    self.panel=THexColor(TResolveThemeValue(colorOverrides[@"panel"],theme[@"panel"]),THexColor(@"#151820",NSColor.windowBackgroundColor));self.muted=THexColor(TResolveThemeValue(colorOverrides[@"muted"],theme[@"muted"]),THexColor(@"#6B7280",NSColor.secondaryLabelColor));self.selection=THexColor(TResolveThemeValue(colorOverrides[@"selection"],theme[@"selection"]),THexColor(@"#2B3445",self.accent));
    NSArray *raw = [colorOverrides[@"palette"] isKindOfClass:NSArray.class] ? colorOverrides[@"palette"] : ([theme[@"palette"] isKindOfClass:NSArray.class] ? theme[@"palette"] : [self fallbackTheme][@"palette"]);
    NSMutableArray *colors = [NSMutableArray arrayWithCapacity:16];
    for (NSUInteger i = 0; i < 16; i++) {
        NSString *hex = i < raw.count ? raw[i] : @"#E8E4DD";
        [colors addObject:THexColor(hex, self.foreground)];
    }
    self.palette = colors;
    NSArray *plainRaw=[theme[@"plainTextPalette"] isKindOfClass:NSArray.class]?theme[@"plainTextPalette"]:@[];NSMutableArray *plainColors=[NSMutableArray arrayWithCapacity:8];for(NSUInteger i=0;i<MIN((NSUInteger)8,plainRaw.count);i++)if([plainRaw[i] isKindOfClass:NSString.class])[plainColors addObject:THexColor(plainRaw[i],self.foreground)];if(!plainColors.count){NSUInteger indexes[]={12,13,14,10,11,9};for(NSUInteger i=0;i<6;i++)[plainColors addObject:self.palette[indexes[i]]];}self.plainTextPalette=plainColors;self.colorizePlainText=[d[@"textColorMode"] isKindOfClass:NSString.class]&&[d[@"textColorMode"] isEqual:@"spectrum"];
    _hasLoadedConfiguration=YES;
}
- (NSArray<NSString *> *)installedThemeNames {NSMutableOrderedSet *names=[NSMutableOrderedSet orderedSet];for(NSString *root in @[[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Themes"],[TConfigDirectoryPath() stringByAppendingPathComponent:@"themes"]])for(NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:root error:nil]?:@[])if([file.pathExtension.lowercaseString isEqual:@"json"])[names addObject:file.stringByDeletingPathExtension];return names.array;}
- (void)useThemeNamed:(NSString *)name {if(![self themeNamed:name])return;NSMutableDictionary *d=[self editableDictionary];d[@"theme"]=name;[d removeObjectForKey:@"profile"];[self writeEditableDictionary:d];}
- (NSMutableDictionary *)normalizedDictionary:(NSDictionary *)source configName:(NSString *)configName {
    NSDictionary *existing=[source isKindOfClass:NSDictionary.class]?source:@{};
    NSMutableDictionary *normalized=[[self defaults] mutableCopy];
    [normalized addEntriesFromDictionary:existing];
    for(NSString *key in @[@"appearance",@"colors",@"window",@"tabs",@"terminalUI",@"motion",@"system",@"updates",@"keybindings"]){
        NSMutableDictionary *nested=[[[self defaults] objectForKey:key] mutableCopy]?:[NSMutableDictionary dictionary];
        if([existing[key] isKindOfClass:NSDictionary.class])[nested addEntriesFromDictionary:existing[key]];
        normalized[key]=nested;
    }
    NSMutableDictionary *plugins=[[[self defaults] objectForKey:@"plugins"] mutableCopy];
    NSDictionary *configuredPlugins=[existing[@"plugins"] isKindOfClass:NSDictionary.class]?existing[@"plugins"]:nil;
    NSSet *legacyDisabled=[NSSet setWithArray:[existing[@"disabledPlugins"] isKindOfClass:NSArray.class]?existing[@"disabledPlugins"]:@[]];
    if(configuredPlugins)[plugins addEntriesFromDictionary:configuredPlugins];
    else {
        for(NSString *identifier in [plugins.allKeys copy])plugins[identifier]=TConfigToggle([self isPluginInstalled:identifier]&&![legacyDisabled containsObject:identifier]);
        NSDictionary *legacyAppearance=[existing[@"appearance"] isKindOfClass:NSDictionary.class]?existing[@"appearance"]:@{};
        if(legacyAppearance[@"topBar"]&&!TConfigBool(legacyAppearance[@"topBar"],YES))plugins[@"borderless-window"]=@"on";
    }
    NSString *extensionRoot=[TConfigDirectoryPath() stringByAppendingPathComponent:@"extensions"];
    for(NSString *identifier in [NSFileManager.defaultManager contentsOfDirectoryAtPath:extensionRoot error:nil]?:@[]){
        if(!TSafeIdentifier(identifier)||[identifier hasPrefix:@"."])continue;
        if(!plugins[identifier])plugins[identifier]=configuredPlugins?@"off":TConfigToggle(![legacyDisabled containsObject:identifier]);
    }
    for(NSString *identifier in [plugins.allKeys copy])if([identifier hasPrefix:@"."])[plugins removeObjectForKey:identifier];
    normalized[@"plugins"]=plugins;
    normalized[@"themeOptions"]=[self installedThemeNames];
    normalized[@"schemaVersion"]=@2;
    NSMutableDictionary *appearance=[normalized[@"appearance"] mutableCopy];[appearance removeObjectForKey:@"topBar"];normalized[@"appearance"]=appearance;
    [normalized removeObjectForKey:@"disabledPlugins"];
    [normalized removeObjectForKey:@"profile"];
    [normalized removeObjectForKey:@"configName"];
    TNormalizeConfigToggles(normalized);
    return normalized;
}
- (void)ensureEditableFile {
    NSFileManager *fm=NSFileManager.defaultManager;[fm createDirectoryAtPath:TConfigDirectoryPath() withIntermediateDirectories:YES attributes:nil error:nil];[fm createDirectoryAtPath:TConfigProfilesPath() withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *selected=TReadSelectedConfigFilename(),*legacyPath=TLegacyConfigPath(),*legacyTarget=[fm destinationOfSymbolicLinkAtPath:legacyPath error:nil];BOOL selectionNeedsWrite=!selected.length;NSDictionary *legacy=TReadJSONDictionaryAtPath(legacyPath);BOOL legacyRegular=!legacyTarget&&[fm fileExistsAtPath:legacyPath];
    if(!selected.length){NSString *legacyName=[legacy[@"configName"] isKindOfClass:NSString.class]?legacy[@"configName"]:nil;selected=TConfigFilename(legacyName)?:@"default.json";}
    NSString *selectedPath=TCanonicalConfigPath(selected);BOOL selectedExists=[fm fileExistsAtPath:selectedPath];NSDictionary *selectedDictionary=TReadJSONDictionaryAtPath(selectedPath);
    if(legacyRegular&&legacy){selectedDictionary=legacy;}
    if(!selectedDictionary&&!selectedExists)selectedDictionary=[self defaults];
    NSError *writeError=nil;if(selectedDictionary){NSMutableDictionary *selectedNormalized=[self normalizedDictionary:selectedDictionary configName:nil];if(![selectedNormalized isEqualToDictionary:selectedDictionary]&&!TWriteJSONDictionary(selectedNormalized,selectedPath,&writeError))TLog(@"could not prepare selected config %@: %@",selected,writeError.localizedDescription);}else TLog(@"preserving invalid selected config %@; continuing with the last known-good settings",selectedPath);
    if(selectionNeedsWrite&&!TWriteSelectedConfigFilename(selected,&writeError))TLog(@"could not select config %@: %@",selected,writeError.localizedDescription);
    for(NSString *file in [fm contentsOfDirectoryAtPath:TConfigProfilesPath() error:nil]?:@[]){NSString *valid=TConfigFilename(file);if(!valid||![valid isEqual:file])continue;NSString *profilePath=TCanonicalConfigPath(file);NSDictionary *profile=TReadJSONDictionaryAtPath(profilePath);if(!profile)continue;NSMutableDictionary *normalized=[self normalizedDictionary:profile configName:nil];if(![normalized isEqualToDictionary:profile])TWriteJSONDictionary(normalized,profilePath,nil);}
    self.path=selectedPath;
    BOOL mayCreateCompatibilityLink=YES;if(legacyRegular&&!legacy){NSString *backup=[TConfigDirectoryPath() stringByAppendingPathComponent:@"config.invalid.json"];if([fm fileExistsAtPath:backup])backup=[TConfigDirectoryPath() stringByAppendingPathComponent:[NSString stringWithFormat:@"config.invalid-%@.json",NSUUID.UUID.UUIDString.lowercaseString]];if([fm moveItemAtPath:legacyPath toPath:backup error:&writeError])TLog(@"preserved invalid legacy config at %@",backup);else{mayCreateCompatibilityLink=NO;TLog(@"could not preserve invalid legacy config: %@",writeError.localizedDescription);}}
    NSString *expectedTarget=[@"configs" stringByAppendingPathComponent:selected];BOOL correctLink=[legacyTarget isEqual:expectedTarget];if(mayCreateCompatibilityLink&&!correctLink){if(legacyTarget||[fm fileExistsAtPath:legacyPath]){if(![fm removeItemAtPath:legacyPath error:&writeError])TLog(@"could not replace legacy config path: %@",writeError.localizedDescription);}[fm createSymbolicLinkAtPath:legacyPath withDestinationPath:expectedTarget error:&writeError];}
}
- (NSMutableDictionary *)editableDictionary {
    [self ensureEditableFile];NSData *data=[NSData dataWithContentsOfFile:self.path];id parsed=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;return [parsed isKindOfClass:NSDictionary.class]?[parsed mutableCopy]:[[self defaults] mutableCopy];
}
- (void)writeEditableDictionary:(NSDictionary *)dictionary {
    NSMutableDictionary *normalized=[self normalizedDictionary:dictionary configName:nil];NSData *data=[NSJSONSerialization dataWithJSONObject:normalized options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:nil];if([data writeToFile:self.path options:NSDataWritingAtomic error:nil])[NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions:@0600} ofItemAtPath:self.path error:nil];[self ensureEditableFile];[self reload];
}
- (BOOL)isPluginInstalled:(NSString *)identifier {return identifier.length&&[NSFileManager.defaultManager fileExistsAtPath:[[TConfigDirectoryPath() stringByAppendingPathComponent:@"extensions"] stringByAppendingPathComponent:identifier]];}
- (BOOL)isPluginEnabled:(NSString *)identifier {return [self isPluginInstalled:identifier]&&TConfigBool(self.pluginStates[identifier],NO);}
- (void)setPlugin:(NSString *)identifier enabled:(BOOL)enabled {if(!TSafeIdentifier(identifier))return;NSMutableDictionary *d=[self editableDictionary];NSDictionary *configured=[d[@"plugins"] isKindOfClass:NSDictionary.class]?d[@"plugins"]:@{};NSMutableDictionary *plugins=[configured mutableCopy];plugins[identifier]=TConfigToggle(enabled);d[@"plugins"]=plugins;[self writeEditableDictionary:d];}
@end

static BOOL TPostCLIRequest(NSDictionary *request) {
    NSData *payload=[NSJSONSerialization dataWithJSONObject:request options:0 error:nil];if(!payload.length||payload.length>8192)return NO;int socketFD=socket(AF_UNIX,SOCK_DGRAM,0);if(socketFD<0)return NO;struct sockaddr_un address={0};address.sun_family=AF_UNIX;strlcpy(address.sun_path,TCLISocketPath().fileSystemRepresentation,sizeof(address.sun_path));address.sun_len=(uint8_t)(offsetof(struct sockaddr_un,sun_path)+strlen(address.sun_path)+1);ssize_t sent=sendto(socketFD,payload.bytes,payload.length,0,(struct sockaddr *)&address,address.sun_len);if(sent<0)TLog(@"CLI socket send failed: %s",strerror(errno));close(socketFD);return sent==(ssize_t)payload.length;
}
static void TPostCLICommand(NSString *command) {TPostCLIRequest(@{@"command":command?:@""});}
static NSDictionary *TRequestCLI(NSDictionary *request,NSTimeInterval timeout) {
    NSString *path=[NSString stringWithFormat:@"/tmp/termatica-reply-%u-%d-%@.sock",getuid(),getpid(),NSUUID.UUID.UUIDString];
    int fd=socket(AF_UNIX,SOCK_DGRAM,0);if(fd<0)return nil;struct sockaddr_un address={0};address.sun_family=AF_UNIX;strlcpy(address.sun_path,path.fileSystemRepresentation,sizeof(address.sun_path));address.sun_len=(uint8_t)(offsetof(struct sockaddr_un,sun_path)+strlen(address.sun_path)+1);
    if(bind(fd,(struct sockaddr *)&address,address.sun_len)<0){close(fd);return nil;}chmod(path.fileSystemRepresentation,0600);NSMutableDictionary *payload=[request mutableCopy];payload[@"replyPath"]=path;
    NSDictionary *result=nil;if(TPostCLIRequest(payload)){struct pollfd wait={.fd=fd,.events=POLLIN};int ready=0;CFAbsoluteTime deadline=CFAbsoluteTimeGetCurrent()+MAX(0.02,timeout);do{int remaining=(int)MAX(1,(deadline-CFAbsoluteTimeGetCurrent())*1000);ready=poll(&wait,1,remaining);}while(ready<0&&errno==EINTR&&CFAbsoluteTimeGetCurrent()<deadline);if(ready>0&&(wait.revents&POLLIN)){uint8_t buffer[8192];ssize_t count=recv(fd,buffer,sizeof(buffer),0);if(count>0){id value=[NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:buffer length:(NSUInteger)count] options:0 error:nil];if([value isKindOfClass:NSDictionary.class])result=value;}}}
    close(fd);unlink(path.fileSystemRepresentation);return result;
}
static BOOL TSendCLIReply(NSString *path,NSDictionary *reply) {
    if(![path isKindOfClass:NSString.class]||![path hasPrefix:[NSString stringWithFormat:@"/tmp/termatica-reply-%u-",getuid()]])return NO;struct stat info={0};if(lstat(path.fileSystemRepresentation,&info)<0||!S_ISSOCK(info.st_mode)||info.st_uid!=getuid())return NO;NSData *data=[NSJSONSerialization dataWithJSONObject:reply options:0 error:nil];if(!data.length||data.length>8192)return NO;
    int fd=socket(AF_UNIX,SOCK_DGRAM,0);if(fd<0)return NO;struct sockaddr_un address={0};address.sun_family=AF_UNIX;strlcpy(address.sun_path,path.fileSystemRepresentation,sizeof(address.sun_path));address.sun_len=(uint8_t)(offsetof(struct sockaddr_un,sun_path)+strlen(address.sun_path)+1);BOOL ok=sendto(fd,data.bytes,data.length,0,(struct sockaddr *)&address,address.sun_len)==(ssize_t)data.length;close(fd);return ok;
}

static NSArray<NSDictionary *> *TModuleItems(void) {
    return @[
      @{@"id":@"terminal-default",@"kind":@"themes",@"icon":@"[T]",@"title":@"TERMINAL DEFAULT",@"detail":@"neutral dark surface with a complete standard ANSI palette"},
      @{@"id":@"amber-crt",@"kind":@"themes",@"icon":@"[T:]",@"title":@"AMBER CRT",@"detail":@"optional phosphor palette, glow and blur"},
      @{@"id":@"ghost-glass",@"kind":@"themes",@"icon":@"[T~]",@"title":@"GHOST GLASS",@"detail":@"transparent cool glass and bar cursor"},
      @{@"id":@"green-screen",@"kind":@"themes",@"icon":@"[T#]",@"title":@"GREEN SCREEN",@"detail":@"opaque green phosphor and underline cursor"},
      @{@"id":@"hello",@"kind":@"plugins",@"icon":@"[>_]",@"title":@"HELLO PROTOCOL",@"detail":@"source-readable extension example, Python 3"},
      @{@"id":@"pi-bridge",@"kind":@"plugins",@"icon":@"[PI]",@"title":@"PI COMMAND BRIDGE",@"detail":@"adds /pi for an installed Pi CLI, Python 3"},
      @{@"id":@"editor-deck",@"kind":@"plugins",@"icon":@"[ED]",@"title":@"EDITOR DECK",@"detail":@"terminal controls for Vim, Neovim, Emacs, Nano, Micro and Helix"},
      @{@"id":@"vim-control",@"kind":@"plugins",@"icon":@"[VI]",@"title":@"VIM CONTROL",@"detail":@"/vim opens files in Vim inside the active terminal"},
      @{@"id":@"neovim-control",@"kind":@"plugins",@"icon":@"[NV]",@"title":@"NEOVIM CONTROL",@"detail":@"/nvim opens files in Neovim inside the active terminal"},
      @{@"id":@"emacs-control",@"kind":@"plugins",@"icon":@"[EM]",@"title":@"EMACS CONTROL",@"detail":@"/emacs opens terminal-mode Emacs with no GUI"},
      @{@"id":@"nano-control",@"kind":@"plugins",@"icon":@"[NA]",@"title":@"NANO CONTROL",@"detail":@"/nano opens files in Nano inside the active terminal"},
      @{@"id":@"micro-control",@"kind":@"plugins",@"icon":@"[MI]",@"title":@"MICRO CONTROL",@"detail":@"/micro opens files in Micro inside the active terminal"},
      @{@"id":@"helix-control",@"kind":@"plugins",@"icon":@"[HX]",@"title":@"HELIX CONTROL",@"detail":@"/hx opens files in Helix inside the active terminal"},
      @{@"id":@"hidden-path",@"kind":@"plugins",@"icon":@"[;/]",@"title":@"HIDDEN PATH",@"detail":@"short prompt paths such as Coding/OpenCloud ;"}
      ,@{@"id":@"hyprland-layout",@"kind":@"plugins",@"icon":@"[HY]",@"title":@"HYPRLAND LAYOUT",@"detail":@"tiles terminal sessions with native snapping and motion"},
      @{@"id":@"unicode-rendering",@"kind":@"plugins",@"icon":@"[U+]",@"title":@"FULL UNICODE",@"detail":@"wide glyphs, emoji and composed grapheme rendering"},
      @{@"id":@"osc-integration",@"kind":@"plugins",@"icon":@"[OSC]",@"title":@"OSC INTEGRATION",@"detail":@"OSC 7 cwd, OSC 8 links and OSC 133 command marks"},
      @{@"id":@"borderless-window",@"kind":@"plugins",@"icon":@"[__]",@"title":@"BORDERLESS WINDOW",@"detail":@"removes the titlebar and traffic lights while keeping rounded corners"}
    ];
}

static NSArray<NSDictionary *> *TBuiltInCommands(NSString *identifier) {
    NSDictionary *editors=@{@"vim":@"Vim",@"nvim":@"Neovim",@"emacs":@"Emacs terminal",@"nano":@"Nano",@"micro":@"Micro",@"hx":@"Helix"};NSDictionary *idToKey=@{@"vim-control":@"vim",@"neovim-control":@"nvim",@"emacs-control":@"emacs",@"nano-control":@"nano",@"micro-control":@"micro",@"helix-control":@"hx"};
    if([identifier isEqual:@"editor-deck"]||idToKey[identifier]){NSArray *keys=idToKey[identifier]?@[idToKey[identifier]]:@[@"vim",@"nvim",@"emacs",@"nano",@"micro",@"hx"];NSMutableArray *commands=[NSMutableArray array];for(NSString *key in keys)[commands addObject:@{@"id":[@"editor." stringByAppendingString:key],@"title":[NSString stringWithFormat:@"Editor: %@ (terminal)",editors[key]],@"slash":[@"/" stringByAppendingString:key],@"terminalCommand":[@"termatica editor " stringByAppendingString:key]}];return commands;}
    if([identifier isEqual:@"pi-bridge"])return @[@{@"id":@"pi-bridge.run",@"title":@"Pi: send prompt",@"slash":@"/pi",@"terminalCommand":@"pi"}];
    if([identifier isEqual:@"hello"])return @[@{@"id":@"hello.run",@"title":@"Hello: write into shell",@"slash":@"/hello",@"terminalCommand":@"printf '\\033[38;2;122;162;247mTermatica\\033[0m %s\\n'"}];
    return @[];
}

static NSString *TShellQuote(NSString *value) {NSString *safe=[(value?:@"") stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"];return [NSString stringWithFormat:@"'%@'",safe];}

static NSString *TEditorControlsScript(NSString *identifier) {
    NSDictionary *all=@{
      @"vim":@{ @"bin":@"vim", @"command":@"vim", @"title":@"Vim" },
      @"nvim":@{ @"bin":@"nvim", @"command":@"nvim", @"title":@"Neovim" },
      @"emacs":@{ @"bin":@"emacs", @"command":@"emacs -nw", @"title":@"Emacs terminal" },
      @"nano":@{ @"bin":@"nano", @"command":@"nano", @"title":@"Nano" },
      @"micro":@{ @"bin":@"micro", @"command":@"micro", @"title":@"Micro" },
      @"hx":@{ @"bin":@"hx", @"command":@"hx", @"title":@"Helix" }
    };
    NSDictionary *idToKey=@{@"vim-control":@"vim",@"neovim-control":@"nvim",@"emacs-control":@"emacs",@"nano-control":@"nano",@"micro-control":@"micro",@"helix-control":@"hx"};
    NSString *only=idToKey[identifier];NSDictionary *editors=only?@{only:all[only]}:all;
    NSData *json=[NSJSONSerialization dataWithJSONObject:editors options:0 error:nil];
    NSString *encoded=[[NSString alloc]initWithData:json encoding:NSUTF8StringEncoding];
    return [NSString stringWithFormat:@"#!/usr/bin/env python3\nimport json,sys,shlex\neditors=%@\nfor line in sys.stdin:\n try:\n  m=json.loads(line)\n  if m.get('method')=='initialize':\n   for key,item in editors.items(): print(json.dumps({'jsonrpc':'2.0','method':'command.register','params':{'id':'editor.'+key,'title':'Editor: '+item['title']+' (terminal)','slash':'/'+key}}),flush=True)\n  elif m.get('method')=='command.execute':\n   key=m.get('params',{}).get('id','').split('.')[-1]; query=m.get('params',{}).get('query',''); item=editors.get(key)\n   if item:\n    text='termatica editor '+shlex.quote(key)+((' '+shlex.quote(query)) if query else '')+'\\n'\n    print(json.dumps({'jsonrpc':'2.0','method':'terminal.sendText','params':{'text':text}}),flush=True)\n except Exception as error:\n  print(json.dumps({'jsonrpc':'2.0','method':'ui.notify','params':{'message':'editor control: '+str(error)}}),flush=True)\n",encoded];
}

static NSString *THiddenPathPromptScript(void) {
    return @"# Termatica Hidden Path prompt integration\n"
    @"_termatica_hidden_path_value() {\n"
    @"  local path=\"$PWD\"\n"
    @"  if [ \"$path\" = \"$HOME\" ] || [ \"$path\" = \"/\" ]; then TERMATICA_HIDDEN_PATH_VALUE=\"\"\n"
    @"  elif [ \"${path#\"$HOME\"/}\" != \"$path\" ]; then TERMATICA_HIDDEN_PATH_VALUE=\"${path#\"$HOME\"/}\"\n"
    @"  else TERMATICA_HIDDEN_PATH_VALUE=\"${path#/}\"\n"
    @"  fi\n"
    @"}\n"
    @"_termatica_hidden_path_precmd() {\n"
    @"  _termatica_hidden_path_value\n"
    @"  if [ -n \"$TERMATICA_HIDDEN_PATH_VALUE\" ]; then PS1=\"$TERMATICA_HIDDEN_PATH_VALUE ; \"; else PS1=\"; \"; fi\n"
    @"  if [ -n \"${ZSH_VERSION:-}\" ]; then PROMPT=\"$PS1\"; fi\n"
    @"}\n"
    @"_termatica_hidden_path_action=\"${1:-on}\"\n"
    @"if [ \"$_termatica_hidden_path_action\" = \"on\" ]; then\n"
    @"  if [ -n \"${ZSH_VERSION:-}\" ]; then\n"
    @"    if [ -z \"${TERMATICA_HIDDEN_PATH_SAVED_PROMPT+x}\" ]; then typeset -g TERMATICA_HIDDEN_PATH_SAVED_PROMPT=\"$PROMPT\"; fi\n"
    @"    autoload -Uz add-zsh-hook\n"
    @"    add-zsh-hook -d precmd _termatica_hidden_path_precmd 2>/dev/null\n"
    @"    add-zsh-hook precmd _termatica_hidden_path_precmd\n"
    @"    _termatica_hidden_path_precmd\n"
    @"  elif [ -n \"${BASH_VERSION:-}\" ]; then\n"
    @"    if [ -z \"${TERMATICA_HIDDEN_PATH_SAVED_PS1+x}\" ]; then TERMATICA_HIDDEN_PATH_SAVED_PS1=\"$PS1\"; TERMATICA_HIDDEN_PATH_SAVED_PROMPT_COMMAND=\"${PROMPT_COMMAND:-}\"; fi\n"
    @"    PROMPT_COMMAND=\"_termatica_hidden_path_precmd${TERMATICA_HIDDEN_PATH_SAVED_PROMPT_COMMAND:+;$TERMATICA_HIDDEN_PATH_SAVED_PROMPT_COMMAND}\"\n"
    @"    _termatica_hidden_path_precmd\n"
    @"  fi\n"
    @"else\n"
    @"  if [ -n \"${ZSH_VERSION:-}\" ]; then\n"
    @"    autoload -Uz add-zsh-hook\n"
    @"    add-zsh-hook -d precmd _termatica_hidden_path_precmd 2>/dev/null\n"
    @"    if [ -n \"${TERMATICA_HIDDEN_PATH_SAVED_PROMPT+x}\" ]; then PROMPT=\"$TERMATICA_HIDDEN_PATH_SAVED_PROMPT\"; PS1=\"$PROMPT\"; unset TERMATICA_HIDDEN_PATH_SAVED_PROMPT; fi\n"
    @"  elif [ -n \"${BASH_VERSION:-}\" ]; then\n"
    @"    if [ -n \"${TERMATICA_HIDDEN_PATH_SAVED_PS1+x}\" ]; then PS1=\"$TERMATICA_HIDDEN_PATH_SAVED_PS1\"; PROMPT_COMMAND=\"$TERMATICA_HIDDEN_PATH_SAVED_PROMPT_COMMAND\"; unset TERMATICA_HIDDEN_PATH_SAVED_PS1 TERMATICA_HIDDEN_PATH_SAVED_PROMPT_COMMAND; fi\n"
    @"  fi\n"
    @"fi\n"
    @"unset _termatica_hidden_path_action TERMATICA_HIDDEN_PATH_VALUE\n";
}

static BOOL TWritePlugin(NSString *identifier,NSDictionary *manifest,NSData *script,NSError **error) {NSString *entry=[manifest[@"entry"] isKindOfClass:NSString.class]?manifest[@"entry"]:@"extension";if(!TSafeIdentifier(identifier)||[entry containsString:@"/"]||[entry containsString:@".."]||!script.length){if(error)*error=[NSError errorWithDomain:@"TermaticaModules" code:1 userInfo:@{NSLocalizedDescriptionKey:@"invalid plugin package"}];return NO;}NSString *root=[TEnsureDirectory(@"extensions") stringByAppendingPathComponent:identifier];NSFileManager *fm=NSFileManager.defaultManager;if(![fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:error])return NO;NSData *json=[NSJSONSerialization dataWithJSONObject:manifest options:NSJSONWritingPrettyPrinted error:error];if(![json writeToFile:[root stringByAppendingPathComponent:@"extension.json"] options:NSDataWritingAtomic error:error])return NO;NSString *path=[root stringByAppendingPathComponent:entry];if(![script writeToFile:path options:NSDataWritingAtomic error:error])return NO;return [fm setAttributes:@{NSFilePosixPermissions:@0755} ofItemAtPath:path error:error];}

static BOOL TInstallModule(NSDictionary *item,TConfig *config,NSError **error) {
    NSString *identifier=item[@"id"],*kind=item[@"kind"];
    if(!TSafeIdentifier(identifier))return NO;
    if([kind isEqual:@"themes"]){NSData *data=[NSData dataWithContentsOfFile:[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:[NSString stringWithFormat:@"Themes/%@.json",identifier]] options:0 error:error];NSDictionary *theme=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:error]:nil;if(![theme isKindOfClass:NSDictionary.class])return NO;NSString *path=[[TEnsureDirectory(@"themes") stringByAppendingPathComponent:identifier] stringByAppendingPathExtension:@"json"];BOOL ok=[data writeToFile:path options:NSDataWritingAtomic error:error];if(ok)[config useThemeNamed:identifier];return ok;}
    if(![kind isEqual:@"plugins"])return NO;
    NSDictionary *manifest=@{@"id":[NSString stringWithFormat:@"com.termatica.%@",identifier],@"name":identifier,@"version":@"1.0.0",@"entry":@"extension.py"};NSString *script=nil;
    if([identifier isEqual:@"editor-deck"]||[identifier hasSuffix:@"-control"]){script=TEditorControlsScript(identifier);}
    else if([@[@"hyprland-layout",@"hidden-path",@"unicode-rendering",@"osc-integration",@"borderless-window"] containsObject:identifier]){script=@"#!/usr/bin/env python3\nimport sys\nfor line in sys.stdin: pass\n";}
    else {NSString *command=[identifier isEqual:@"pi-bridge"]?@"pi":@"printf '\\033[38;2;122;162;247mTermatica\\033[0m %s\\n'";NSString *slash=[identifier isEqual:@"pi-bridge"]?@"/pi":@"/hello";NSString *title=[identifier isEqual:@"pi-bridge"]?@"Pi: send prompt":@"Hello: write into shell";script=[NSString stringWithFormat:@"#!/usr/bin/env python3\nimport json,sys,shlex\nfor line in sys.stdin:\n try:\n  m=json.loads(line)\n  if m.get('method')=='initialize': print(json.dumps({'jsonrpc':'2.0','method':'command.register','params':{'id':'%@.run','title':'%@','slash':'%@'}}),flush=True)\n  elif m.get('method')=='command.execute':\n   q=m.get('params',{}).get('query',''); print(json.dumps({'jsonrpc':'2.0','method':'terminal.sendText','params':{'text':\"%@ \"+shlex.quote(q)+\"\\n\"}}),flush=True)\n except Exception: pass\n",identifier,title,slash,command];}
    BOOL ok=TWritePlugin(identifier,manifest,[script dataUsingEncoding:NSUTF8StringEncoding],error);
    if(ok&&[identifier isEqual:@"hidden-path"]){NSString *path=[[[TConfigDirectoryPath() stringByAppendingPathComponent:@"extensions"] stringByAppendingPathComponent:identifier] stringByAppendingPathComponent:@"prompt.sh"];ok=[[THiddenPathPromptScript() dataUsingEncoding:NSUTF8StringEncoding] writeToFile:path options:NSDataWritingAtomic error:error];}
    // Called only for modules the profile already enables.
    return ok;
}

static volatile sig_atomic_t TMenuInterrupted=0;
static void TMenuSignal(int signalNumber){TMenuInterrupted=1;}

static NSString *TConfigProfileDirectory(void){return TEnsureDirectory(@"configs");}
static NSString *TConfigProfilePath(NSString *name){return TCanonicalConfigPath(name);}
static NSArray<NSString *> *TConfigProfileNames(void){NSMutableArray<NSString *> *names=[NSMutableArray array];for(NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:TConfigProfileDirectory() error:nil]?:@[]){NSString *valid=TConfigFilename(file);if(valid&&[valid isEqual:file])[names addObject:file];}[names sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];NSString *current=TReadSelectedConfigFilename();NSUInteger index=current.length?[names indexOfObject:current]:NSNotFound;if(index!=NSNotFound&&index){[names removeObjectAtIndex:index];[names insertObject:current atIndex:0];}return names;}
static BOOL TConfigProfileIsValid(NSString *name){return TReadJSONDictionaryAtPath(TConfigProfilePath(name))!=nil;}
static NSMutableDictionary *TReadActiveConfig(TConfig *config){[config ensureEditableFile];NSData *data=[NSData dataWithContentsOfFile:config.path];id value=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;return [value isKindOfClass:NSDictionary.class]?[value mutableCopy]:[NSMutableDictionary dictionary];}
static BOOL TWriteJSONDictionary(NSDictionary *dictionary,NSString *path,NSError **error){NSMutableDictionary *normalized=[dictionary mutableCopy];TNormalizeConfigToggles(normalized);NSData *data=[NSJSONSerialization dataWithJSONObject:normalized options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:error];if(!data)return NO;BOOL ok=[data writeToFile:path options:NSDataWritingAtomic error:error];if(ok)[NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions:@0600} ofItemAtPath:path error:nil];return ok;}
static NSString *TActiveConfigName(TConfig *config){[config ensureEditableFile];return config.path.lastPathComponent?:@"default.json";}
static NSString *TSaveConfigNamed(NSString *name,TConfig *config){NSString *file=TConfigFilename(name);if(!file)return @"[ INVALID ] use letters, numbers, dot, dash or underscore";NSString *path=TConfigProfilePath(file);if([NSFileManager.defaultManager fileExistsAtPath:path])return [NSString stringWithFormat:@"[ EXISTS ] %@",file];NSMutableDictionary *profile=[config normalizedDictionary:[config defaults] configName:nil];NSError *error=nil;if(!TWriteJSONDictionary(profile,path,&error))return [NSString stringWithFormat:@"[ FAILED ] %@",error.localizedDescription?:@"could not create config"];if(!TWriteSelectedConfigFilename(file,&error)){[NSFileManager.defaultManager removeItemAtPath:path error:nil];return [NSString stringWithFormat:@"[ FAILED ] %@",error.localizedDescription?:@"could not select config"];}[config ensureEditableFile];[config reload];TPostCLICommand(@"reloadIfChanged");return [NSString stringWithFormat:@"[ CREATED + CURRENT ] %@",file];}
static NSString *TUseConfigNamed(NSString *name,TConfig *config){NSString *file=TConfigFilename(name);if(!file)return @"[ INVALID ] config filename";NSDictionary *value=TReadJSONDictionaryAtPath(TConfigProfilePath(file));if(!value)return [NSString stringWithFormat:@"[ INVALID OR MISSING ] %@",file];NSMutableDictionary *profile=[config normalizedDictionary:value configName:nil];NSError *error=nil;if(!TWriteJSONDictionary(profile,TConfigProfilePath(file),&error)||!TWriteSelectedConfigFilename(file,&error))return [NSString stringWithFormat:@"[ FAILED ] %@",error.localizedDescription?:@"could not select config"];[config ensureEditableFile];[config reload];TPostCLICommand(@"reloadIfChanged");return [NSString stringWithFormat:@"[ CURRENT ] %@",file];}
static NSString *TRenameConfig(NSString *oldName,NSString *newName,TConfig *config){NSString *oldFile=TConfigFilename(oldName),*newFile=TConfigFilename(newName);if(!oldFile||!newFile)return @"[ INVALID ] config filename";NSString *oldPath=TConfigProfilePath(oldFile),*newPath=TConfigProfilePath(newFile);NSFileManager *fm=NSFileManager.defaultManager;if(![fm fileExistsAtPath:oldPath])return [NSString stringWithFormat:@"[ NOT FOUND ] %@",oldFile];if([fm fileExistsAtPath:newPath])return [NSString stringWithFormat:@"[ EXISTS ] %@",newFile];BOOL wasActive=[TActiveConfigName(config) isEqual:oldFile];NSError *error=nil;if(![fm moveItemAtPath:oldPath toPath:newPath error:&error])return [NSString stringWithFormat:@"[ FAILED ] %@",error.localizedDescription?:@"could not rename config"];if(wasActive&&!TWriteSelectedConfigFilename(newFile,&error)){[fm moveItemAtPath:newPath toPath:oldPath error:nil];return [NSString stringWithFormat:@"[ FAILED ] %@",error.localizedDescription?:@"could not update selection"];}[config ensureEditableFile];[config reload];if(wasActive)TPostCLICommand(@"reloadIfChanged");return [NSString stringWithFormat:@"[ RENAMED ] %@ -> %@",oldFile,newFile];}
static NSString *TDeleteConfig(NSString *name,TConfig *config){NSString *file=TConfigFilename(name);if(!file)return @"[ INVALID ] config filename";NSString *path=TConfigProfilePath(file);NSFileManager *fm=NSFileManager.defaultManager;if(![fm fileExistsAtPath:path])return [NSString stringWithFormat:@"[ NOT FOUND ] %@",file];BOOL wasActive=[TActiveConfigName(config) isEqual:file];NSArray *others=[TConfigProfileNames() filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *candidate,NSDictionary *bindings){return ![candidate isEqual:file]&&TConfigProfileIsValid(candidate);}]];if(wasActive&&!others.count)return @"[ REQUIRED ] cannot delete the only valid config";NSError *error=nil;NSString *replacement=wasActive?others.firstObject:nil;if(wasActive&&!TWriteSelectedConfigFilename(replacement,&error))return [NSString stringWithFormat:@"[ FAILED ] %@",error.localizedDescription?:@"could not select replacement"];if(![fm removeItemAtPath:path error:&error]){if(wasActive)TWriteSelectedConfigFilename(file,nil);return [NSString stringWithFormat:@"[ FAILED ] %@",error.localizedDescription?:@"could not delete config"];}[config ensureEditableFile];[config reload];if(wasActive)TPostCLICommand(@"reloadIfChanged");return wasActive?[NSString stringWithFormat:@"[ DELETED ] %@  [ CURRENT ] %@",file,replacement]:[NSString stringWithFormat:@"[ DELETED ] %@",file];}
static NSString *TConfigPrompt(struct termios original,struct termios raw,NSString *prompt){tcsetattr(STDIN_FILENO,TCSAFLUSH,&original);fputs("\033[?25h\n",stdout);fprintf(stdout,"%s",prompt.UTF8String);fflush(stdout);char input[2048]={0};NSString *answer=@"";if(fgets(input,sizeof(input),stdin))answer=[[NSString stringWithUTF8String:input] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];tcsetattr(STDIN_FILENO,TCSAFLUSH,&raw);fputs("\033[?25l",stdout);return answer;}
static id TConfigValueAtPath(NSDictionary *dictionary,NSString *path) {
    id value=dictionary;for(NSString *part in [path componentsSeparatedByString:@"."]){if(![value isKindOfClass:NSDictionary.class])return nil;value=value[part];}return value;
}
static void TConfigSetValueAtPath(NSMutableDictionary *dictionary,NSString *path,id value) {
    NSArray<NSString *> *parts=[path componentsSeparatedByString:@"."];NSMutableDictionary *cursor=dictionary;
    for(NSUInteger i=0;i+1<parts.count;i++){id nested=cursor[parts[i]];NSMutableDictionary *next=[nested isKindOfClass:NSDictionary.class]?[nested mutableCopy]:[NSMutableDictionary dictionary];cursor[parts[i]]=next;cursor=next;}
    if(value)cursor[parts.lastObject]=value;else[cursor removeObjectForKey:parts.lastObject];
}
static NSDictionary *TSetting(NSString *label,NSString *path,NSString *type,NSArray *options,NSNumber *minimum,NSNumber *maximum,NSNumber *step) {
    NSMutableDictionary *setting=[@{@"label":label,@"path":path,@"type":type} mutableCopy];if(options)setting[@"options"]=options;if(minimum)setting[@"min"]=minimum;if(maximum)setting[@"max"]=maximum;if(step)setting[@"step"]=step;return setting;
}
static NSArray *TOptionsIncludingCurrent(id current,NSArray *candidates) {
    NSMutableArray *options=[NSMutableArray array];if(current&&current!=NSNull.null)[options addObject:current];for(id candidate in candidates)if(candidate&&![options containsObject:candidate])[options addObject:candidate];return options;
}
static NSArray *TMonospacedFontOptions(NSString *current) {
    NSMutableArray *fonts=[NSMutableArray arrayWithArray:TOptionsIncludingCurrent(current,@[@"Monaco",@"Menlo",@"SF Mono"])];
    for(NSString *family in NSFontManager.sharedFontManager.availableFontFamilies){NSFont *font=[NSFont fontWithName:family size:11];if(font&&(font.fontDescriptor.symbolicTraits&NSFontDescriptorTraitMonoSpace)&&![fonts containsObject:family])[fonts addObject:family];}
    return fonts;
}
static NSArray *TShellOptions(NSString *current) {
    NSMutableArray *shells=[NSMutableArray arrayWithArray:TOptionsIncludingCurrent(current,@[@"/bin/zsh",@"/bin/bash",@"/bin/sh"])];
    NSString *contents=[NSString stringWithContentsOfFile:@"/etc/shells" encoding:NSUTF8StringEncoding error:nil];for(NSString *line in [contents componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]){NSString *path=[line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];if([path hasPrefix:@"/"]&&[NSFileManager.defaultManager isExecutableFileAtPath:path]&&![shells containsObject:path])[shells addObject:path];}
    return shells;
}
static NSArray<NSDictionary *> *TUnifiedConfigSections(TConfig *config) {
    NSDictionary *active=TReadActiveConfig(config);
    NSSet *integratedPlugins=[NSSet setWithArray:@[@"hyprland-layout",@"unicode-rendering",@"osc-integration",@"borderless-window"]];NSMutableArray *pluginRows=[NSMutableArray array];for(NSString *identifier in [config.pluginStates.allKeys sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)])if(![integratedPlugins containsObject:identifier])[pluginRows addObject:TSetting(identifier.uppercaseString,[@"plugins." stringByAppendingString:identifier],@"bool",nil,nil,nil,nil)];
    NSMutableArray *bindingRows=[NSMutableArray array];for(NSString *identifier in [config.keybindings.allKeys sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]){if([identifier isEqual:@"newVerticalTab"])continue;NSString *path=[@"keybindings." stringByAppendingString:identifier];[bindingRows addObject:TSetting(identifier,path,@"shortcut",nil,nil,nil,nil)];}
    NSArray *themes=config.installedThemeNames.count?config.installedThemeNames:@[@"terminal-default"];
    NSArray *colours=@[@"theme",@"#F2FAF8",@"#7DD3FC",@"#7CE38B",@"#FFE083",@"#FF8787",@"#DDB2F4",@"#67B7F7",@"#FFFFFF",@"#000000"];
    id background=TConfigValueAtPath(active,@"colors.background");id foreground=TConfigValueAtPath(active,@"colors.foreground");id cursor=TConfigValueAtPath(active,@"colors.cursor");id accent=TConfigValueAtPath(active,@"colors.accent");id panel=TConfigValueAtPath(active,@"colors.panel");id muted=TConfigValueAtPath(active,@"colors.muted");id selection=TConfigValueAtPath(active,@"colors.selection");id palette=TConfigValueAtPath(active,@"colors.palette");
    id shellArguments=TConfigValueAtPath(active,@"shellArguments");id fontFeatures=TConfigValueAtPath(active,@"fontFeatures");
    return @[
      @{@"title":@"APPEARANCE",@"detail":@"theme, type, colour, transparency and effects",@"rows":@[
        TSetting(@"Theme",@"theme",@"option",themes,nil,nil,nil),TSetting(@"Font",@"fontName",@"option",TMonospacedFontOptions(config.fontName),nil,nil,nil),TSetting(@"Font size",@"fontSize",@"number",nil,@8,@48,@1),
        TSetting(@"Font features",@"fontFeatures",@"option",TOptionsIncludingCurrent(fontFeatures,@[@[],@[@"calt"],@[@"liga"],@[@"calt",@"liga"],@[@"calt",@"liga",@"zero"],@[@"ss01"],@[@"ss02"]]),nil,nil,nil),TSetting(@"Text colour mode",@"textColorMode",@"option",@[@"ansi",@"spectrum"],nil,nil,nil),TSetting(@"Content padding",@"padding",@"number",nil,@0,@40,@1),
        TSetting(@"Background colour",@"colors.background",@"option",TOptionsIncludingCurrent(background,colours),nil,nil,nil),TSetting(@"Foreground colour",@"colors.foreground",@"option",TOptionsIncludingCurrent(foreground,colours),nil,nil,nil),TSetting(@"Cursor colour",@"colors.cursor",@"option",TOptionsIncludingCurrent(cursor,colours),nil,nil,nil),TSetting(@"Accent colour",@"colors.accent",@"option",TOptionsIncludingCurrent(accent,colours),nil,nil,nil),TSetting(@"Panel colour",@"colors.panel",@"option",TOptionsIncludingCurrent(panel,colours),nil,nil,nil),TSetting(@"Muted colour",@"colors.muted",@"option",TOptionsIncludingCurrent(muted,colours),nil,nil,nil),TSetting(@"Selection colour",@"colors.selection",@"option",TOptionsIncludingCurrent(selection,colours),nil,nil,nil),TSetting(@"ANSI palette",@"colors.palette",@"option",TOptionsIncludingCurrent(palette,@[@"theme",TStandardPaletteHex()]),nil,nil,nil),
        TSetting(@"Background opacity",@"appearance.backgroundOpacity",@"number-theme",nil,@0.08,@1,@0.05),TSetting(@"Window opacity",@"appearance.windowOpacity",@"number-theme",nil,@0.20,@1,@0.05),TSetting(@"Blur",@"appearance.blur",@"bool-theme",nil,nil,nil,nil),TSetting(@"Blur material",@"appearance.blurMaterial",@"option-theme",@[@"hud",@"popover",@"sidebar",@"menu",@"under-window"],nil,nil,nil),TSetting(@"Glow",@"appearance.glow",@"number-theme",nil,@0,@1,@0.05),TSetting(@"Scanlines",@"appearance.scanlines",@"number-theme",nil,@0,@1,@0.05),TSetting(@"Scanline spacing",@"terminalUI.scanlineSpacing",@"number",nil,@1,@16,@1),TSetting(@"Scanline thickness",@"terminalUI.scanlineThickness",@"number",nil,@1,@16,@1),TSetting(@"Vignette",@"appearance.vignette",@"number-theme",nil,@0,@1,@0.05),TSetting(@"Vignette layers",@"terminalUI.vignetteLayers",@"number",nil,@1,@24,@1),TSetting(@"Cursor style",@"appearance.cursorStyle",@"option-theme",@[@"block",@"bar",@"underline"],nil,nil,nil),TSetting(@"Cursor thickness",@"terminalUI.cursorThickness",@"number",nil,@1,@8,@1),TSetting(@"Block cursor opacity",@"terminalUI.cursorBlockOpacity",@"number",nil,@0.05,@1,@0.05),TSetting(@"Inactive cursor opacity",@"terminalUI.cursorInactiveOpacity",@"number",nil,@0.02,@1,@0.05)
      ]},
      @{@"title":@"PERFORMANCE",@"detail":@"renderer, memory and compatibility work",@"rows":@[
        TSetting(@"Renderer",@"appearance.renderer",@"option",@[@"appkit",@"metal"],nil,nil,nil),TSetting(@"Scrollback lines",@"scrollback",@"number",nil,@100,@100000,@500),TSetting(@"Unicode rendering",@"plugins.unicode-rendering",@"bool",nil,nil,nil,nil),TSetting(@"OSC integration",@"plugins.osc-integration",@"bool",nil,nil,nil,nil),
        TSetting(@"Metal presentation",@"appearance.metalPresentation",@"option",@[@"adaptive",@"synchronized",@"immediate"],nil,nil,nil),
        TSetting(@"Adaptive output",@"appearance.adaptiveOutput",@"bool",nil,nil,nil,nil)
      ]},
      @{@"title":@"TABS & TILING",@"detail":@"tabs, rail and Hyprland layout",@"rows":@[
        TSetting(@"Hyprland layout",@"plugins.hyprland-layout",@"bool",nil,nil,nil,nil),TSetting(@"Rail width",@"tabs.railWidth",@"number",nil,@20,@120,@1),TSetting(@"Auto hide rail",@"tabs.autoHide",@"bool",nil,nil,nil,nil),TSetting(@"Hide delay",@"tabs.hideDelay",@"number",nil,@1,@30,@1),TSetting(@"Tile gap",@"tabs.tileGap",@"number",nil,@0,@48,@1),TSetting(@"Screen inset",@"tabs.screenInset",@"number",nil,@0,@120,@1),TSetting(@"Hyprland blur",@"tabs.hyprlandBlur",@"bool-theme",nil,nil,nil,nil),TSetting(@"Rail margin",@"tabs.railMargin",@"number",nil,@0,@48,@1),TSetting(@"Rail corner radius",@"tabs.railCornerRadius",@"number",nil,@0,@48,@1),TSetting(@"Button corner radius",@"tabs.buttonCornerRadius",@"number",nil,@0,@32,@1),TSetting(@"Button font size",@"tabs.buttonFontSize",@"number",nil,@8,@28,@1),TSetting(@"Button inset",@"tabs.buttonInset",@"number",nil,@0,@16,@1),TSetting(@"Minimum item height",@"tabs.minimumHeight",@"number",nil,@12,@64,@1),TSetting(@"Maximum item height",@"tabs.maximumHeight",@"number",nil,@12,@96,@1),TSetting(@"Selected opacity",@"tabs.selectedOpacity",@"number",nil,@0,@1,@0.05),TSetting(@"Hover opacity",@"tabs.hoverOpacity",@"number",nil,@0,@1,@0.05),TSetting(@"Rail opacity",@"tabs.railOpacity",@"number",nil,@0,@1,@0.05),TSetting(@"Blur rail opacity",@"tabs.railBlurOpacity",@"number",nil,@0,@1,@0.05),TSetting(@"Edge opacity",@"tabs.edgeOpacity",@"number",nil,@0,@1,@0.05),TSetting(@"Collapsed rail peek",@"tabs.collapsedPeek",@"number",nil,@0,@24,@1)
      ]},
      @{@"title":@"WINDOW",@"detail":@"dimensions, corners and native surface",@"rows":@[
        TSetting(@"Initial width",@"window.initialWidth",@"number",nil,@320,@3840,@20),TSetting(@"Initial height",@"window.initialHeight",@"number",nil,@200,@2160,@20),
        TSetting(@"Minimum width",@"window.minimumWidth",@"number",nil,@240,@1920,@20),TSetting(@"Minimum height",@"window.minimumHeight",@"number",nil,@160,@1080,@20),
        TSetting(@"Window corner radius",@"window.cornerRadius",@"number",nil,@0,@64,@1),TSetting(@"Tile corner radius",@"window.tileCornerRadius",@"number",nil,@0,@64,@1),
        TSetting(@"Window shadow",@"window.shadow",@"bool",nil,nil,nil,nil),TSetting(@"Borderless window",@"plugins.borderless-window",@"bool",nil,nil,nil,nil)
      ]},
      @{@"title":@"TERMINAL & INPUT",@"detail":@"shell, clipboard, bell, scrolling and search",@"rows":@[
        TSetting(@"Shell",@"shell",@"option",TShellOptions(config.shell),nil,nil,nil),TSetting(@"Shell arguments",@"shellArguments",@"option",TOptionsIncludingCurrent(shellArguments,@[@[@"-l"],@[],@[@"-i"],@[@"-l",@"-i"]]),nil,nil,nil),TSetting(@"Unsafe paste protection",@"system.pasteProtection",@"bool",nil,nil,nil,nil),TSetting(@"Secure password input",@"system.secureKeyboard",@"bool",nil,nil,nil,nil),TSetting(@"Shell integration",@"system.shellIntegration",@"bool",nil,nil,nil,nil),TSetting(@"Clipboard reads",@"system.clipboardRead",@"option",@[@"ask",@"allow",@"deny"],nil,nil,nil),TSetting(@"Clipboard writes",@"system.clipboardWrite",@"option",@[@"ask",@"allow",@"deny"],nil,nil,nil),TSetting(@"Bell style",@"system.bellStyle",@"option",@[@"sound",@"visual",@"both",@"none"],nil,nil,nil),TSetting(@"Scrollbar width",@"terminalUI.scrollbarWidth",@"number",nil,@1,@16,@0.5),
        TSetting(@"Scrollbar margin",@"terminalUI.scrollbarMargin",@"number",nil,@0,@32,@1),TSetting(@"Minimum thumb",@"terminalUI.scrollbarMinimumThumb",@"number",nil,@4,@160,@2),
        TSetting(@"Scrollbar opacity",@"terminalUI.scrollbarOpacity",@"number",nil,@0.05,@1,@0.05),
        TSetting(@"Search width",@"terminalUI.searchWidth",@"number",nil,@180,@800,@20),TSetting(@"Search height",@"terminalUI.searchHeight",@"number",nil,@24,@80,@2),
        TSetting(@"Search corner radius",@"terminalUI.searchCornerRadius",@"number",nil,@0,@32,@1)
      ]},
      @{@"title":@"MOTION",@"detail":@"animation switches, speed and timing",@"rows":@[
        TSetting(@"Animations",@"tabs.animations",@"bool",nil,nil,nil,nil),TSetting(@"Animation speed",@"tabs.animationSpeed",@"number",nil,@0.25,@4,@0.10),TSetting(@"Launch animations",@"motion.launchAnimations",@"bool",nil,nil,nil,nil),TSetting(@"Tab animations",@"motion.tabAnimations",@"bool",nil,nil,nil,nil),TSetting(@"Split animations",@"motion.splitAnimations",@"bool",nil,nil,nil,nil),TSetting(@"Launch duration",@"motion.launchDuration",@"number",nil,@0.05,@2,@0.05),TSetting(@"Terminal duration",@"motion.terminalDuration",@"number",nil,@0.05,@2,@0.05),
        TSetting(@"Layout duration",@"motion.layoutDuration",@"number",nil,@0.03,@1,@0.03)
      ]},
      @{@"title":@"EXTENSIONS",@"detail":@"optional installed terminal capabilities",@"rows":pluginRows},
      @{@"title":@"UPDATES",@"detail":@"release checks and source repository",@"rows":@[TSetting(@"Check on launch",@"updates.checkOnLaunch",@"bool",nil,nil,nil,nil),TSetting(@"Update repository",@"updates.repository",@"option",TOptionsIncludingCurrent(config.updateRepository,@[@"sebastianmiletic/termatica"]),nil,nil,nil)]},
      @{@"title":@"KEYBINDINGS",@"detail":@"every application shortcut",@"rows":bindingRows}
    ];
}
static NSString *TConfigDisplayValue(id value) {
    if(!value||value==NSNull.null)return @"unset";if([value isKindOfClass:NSNumber.class]){if(CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID())return [value boolValue]?@"ON":@"OFF";double number=[value doubleValue];return fabs(number-round(number))<0.0001?[NSString stringWithFormat:@"%.0f",number]:[NSString stringWithFormat:@"%.2f",number];}
    if([value isKindOfClass:NSString.class]){if(![value length])return @"DISABLED";NSString *token=[value lowercaseString];if([@[@"on",@"true",@"yes",@"1"] containsObject:token])return @"ON";if([@[@"off",@"false",@"no",@"0"] containsObject:token])return @"OFF";return value;}if([value isKindOfClass:NSArray.class]&&[value isEqual:TStandardPaletteHex()])return @"STANDARD 16";NSData *data=[NSJSONSerialization dataWithJSONObject:value options:0 error:nil];NSString *json=data?[[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding]:[value description];return json.length>42?[[json substringToIndex:39] stringByAppendingString:@"..."]:json;
}
static BOOL TCommitUnifiedConfig(TConfig *config,NSMutableDictionary *dictionary,NSString **message) {
    TNormalizeConfigToggles(dictionary);NSError *error=nil;if(!TWriteJSONDictionary(dictionary,config.path,&error)){if(message)*message=[NSString stringWithFormat:@"FAILED: %@",error.localizedDescription?:@"could not write config"];return NO;}[config ensureEditableFile];[config reload];struct stat socketInfo={0};BOOL listener=lstat(TCLISocketPath().fileSystemRepresentation,&socketInfo)==0&&S_ISSOCK(socketInfo.st_mode)&&socketInfo.st_uid==getuid();NSDictionary *reply=listener?TRequestCLI(@{@"command":@"reloadIfChanged"},0.35):nil;if(message)*message=reply?@"SAVED + APPLIED":@"SAVED";return YES;
}
static id TParseConfigInput(NSString *input,NSString *type) {
    if(!input.length)return nil;if([type isEqual:@"number"]||[type isEqual:@"number-theme"]){if([input.lowercaseString isEqual:@"theme"]&&[type hasSuffix:@"theme"])return @"theme";NSScanner *scanner=[NSScanner scannerWithString:input];double value=0;if([scanner scanDouble:&value]&&scanner.isAtEnd)return @(value);return nil;}
    if([type isEqual:@"bool"]||[type isEqual:@"bool-theme"]){NSString *lower=input.lowercaseString;if([lower isEqual:@"theme"]&&[type hasSuffix:@"theme"])return @"theme";if([@[@"on",@"true",@"yes",@"1"] containsObject:lower])return @"on";if([@[@"off",@"false",@"no",@"0"] containsObject:lower])return @"off";return nil;}
    if([type isEqual:@"json"]){NSData *data=[input dataUsingEncoding:NSUTF8StringEncoding];return [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:nil];}
    return input;
}
static BOOL TChangeConfigSetting(TConfig *config,NSDictionary *setting,NSInteger direction,NSString *promptValue,NSString **message) {
    NSMutableDictionary *dictionary=TReadActiveConfig(config);NSString *path=setting[@"path"],*type=setting[@"type"];id current=TConfigValueAtPath(dictionary,path);id next=nil;
    if(promptValue)next=TParseConfigInput(promptValue,type);
    else if([type hasPrefix:@"bool"]){if([type hasSuffix:@"theme"]){NSArray *options=@[@"theme",@"on",@"off"];NSString *token=[current isKindOfClass:NSString.class]?[current lowercaseString]:TConfigToggle(TConfigBool(current,NO));NSInteger index=[options indexOfObject:token];if(index==NSNotFound)index=0;next=options[(index+direction+(NSInteger)options.count)%(NSInteger)options.count];}else next=TConfigToggle(!TConfigBool(current,NO));}
    else if([type hasPrefix:@"option"]){NSMutableArray *options=[NSMutableArray array];if([type hasSuffix:@"theme"])[options addObject:@"theme"];[options addObjectsFromArray:setting[@"options"]?:@[]];NSInteger index=[options indexOfObject:current];if(index==NSNotFound)index=0;next=options[(index+direction+(NSInteger)options.count)%(NSInteger)options.count];}
    else if([type hasPrefix:@"number"]){if([type hasSuffix:@"theme"]&&[current isKindOfClass:NSString.class])next=setting[@"min"];else if([type hasSuffix:@"theme"]&&direction<0&&[current doubleValue]<=[setting[@"min"] doubleValue])next=@"theme";else{double value=[current doubleValue]+direction*[setting[@"step"] doubleValue];next=@(MAX([setting[@"min"] doubleValue],MIN([setting[@"max"] doubleValue],value)));}}
    if(!next){if(message)*message=@"INVALID VALUE";return NO;}TConfigSetValueAtPath(dictionary,path,next);return TCommitUnifiedConfig(config,dictionary,message);
}
static void TDrawUnifiedRoot(NSArray<NSDictionary *> *sections,NSUInteger selected,TConfig *config,NSString *message) {
    fputs("\033[2J\033[H\033[38;2;122;162;247m  TERMATICA CONFIG / SETTINGS\n\033[0m",stdout);fprintf(stdout,"\033[38;2;107;114;128m  current  %-24s  file  %s\033[0m\n\n",TActiveConfigName(config).UTF8String,config.path.fileSystemRepresentation);
    NSArray *titles=[sections valueForKey:@"title"],*details=[sections valueForKey:@"detail"];
    for(NSUInteger i=0;i<titles.count;i++){BOOL active=i==selected;fputs(active?"\033[48;2;43;52;69m\033[38;2;238;241;245m":"\033[38;2;216;222;233m",stdout);fprintf(stdout," %c  %-20.20s  %-48.48s\033[0m\n",active?'>':' ',[titles[i] UTF8String],[details[i] UTF8String]);}
    fputs("\n\033[38;2;107;114;128m  UP/DOWN move   ENTER open   ESC/Q config files\033[0m",stdout);if(message.length)fprintf(stdout,"\n\033[38;2;152;195;121m  %s\033[0m",message.UTF8String);fflush(stdout);
}
static BOOL TReadMenuKey(unsigned char *key,NSInteger *direction) {
    *direction=0;if(read(STDIN_FILENO,key,1)!=1)return NO;if(*key!=27)return YES;
    struct pollfd descriptor={.fd=STDIN_FILENO,.events=POLLIN};if(poll(&descriptor,1,60)<=0){*key='q';return YES;}
    unsigned char prefix=0;if(read(STDIN_FILENO,&prefix,1)!=1||(prefix!='['&&prefix!='O')){*key='q';return YES;}
    descriptor.revents=0;if(poll(&descriptor,1,60)<=0){*key='q';return YES;}unsigned char final=0;if(read(STDIN_FILENO,&final,1)!=1){*key='q';return YES;}
    if(final=='A')*key='k';else if(final=='B')*key='j';else if(final=='C'){*key='l';*direction=1;}else if(final=='D'){*key='h';*direction=-1;}else *key='q';return YES;
}
static NSString *TReadKeybindingCaptureLine(int timeoutMilliseconds) {
    NSMutableData *line=[NSMutableData data];while(!TMenuInterrupted&&line.length<512){struct pollfd descriptor={.fd=STDIN_FILENO,.events=POLLIN};int ready=poll(&descriptor,1,timeoutMilliseconds);if(ready==0)return nil;if(ready<0){if(errno==EINTR)continue;return nil;}unsigned char byte=0;if(read(STDIN_FILENO,&byte,1)!=1)continue;if(byte=='\n'||byte=='\r')break;[line appendBytes:&byte length:1];}return [[NSString alloc]initWithData:line encoding:NSUTF8StringEncoding];
}
static NSString *TCaptureConfigShortcut(NSString **status) {
    NSString *token=[NSUUID.UUID.UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""];fprintf(stdout,"\033]777;term-keybinding-capture;%s\a",token.UTF8String);fflush(stdout);NSString *ready=TReadKeybindingCaptureLine(2000),*expectedReady=[NSString stringWithFormat:@"TERMATICABIND:READY:%@",token];if(![ready isEqual:expectedReady]){fprintf(stdout,"\033]777;term-keybinding-cancel;%s\a",token.UTF8String);fflush(stdout);if(status)*status=@"CAPTURE UNAVAILABLE — RESTART TERMATICA AND TRY AGAIN";return nil;}fputs("\n\033[38;2;255;224;131m  READING... press the desired shortcut   ESC cancel\033[0m",stdout);fflush(stdout);NSString *response=TReadKeybindingCaptureLine(30000);fprintf(stdout,"\033]777;term-keybinding-cancel;%s\a",token.UTF8String);fflush(stdout);NSString *prefix=[NSString stringWithFormat:@"TERMATICABIND:VALUE:%@:",token];if(![response hasPrefix:prefix]){if(status)*status=response?@"INVALID SHORTCUT — TRY AGAIN":@"CAPTURE TIMED OUT";return nil;}NSString *shortcut=[response substringFromIndex:prefix.length];if(!shortcut.length&&status)*status=@"CANCELLED";return shortcut.length?shortcut:nil;
}
static NSUInteger TConfigMenuVisibleRows(NSUInteger reservedRows) {
    struct winsize size={0};NSUInteger terminalRows=24;if(ioctl(STDOUT_FILENO,TIOCGWINSZ,&size)==0&&size.ws_row)terminalRows=size.ws_row;return terminalRows>reservedRows+3?terminalRows-reservedRows:4;
}
static void TDrawConfigFilesHome(NSArray<NSString *> *names,NSUInteger selected,TConfig *config,NSString *message) {
    NSString *current=TActiveConfigName(config);fputs("\033[2J\033[H\033[38;2;122;162;247m  TERMATICA CONFIG / CONFIG FILES\033[0m\n",stdout);fprintf(stdout,"\033[38;2;107;114;128m  folder  %s\n  current %s\033[0m\n\n",TConfigProfileDirectory().fileSystemRepresentation,current.UTF8String);
    NSUInteger visible=TConfigMenuVisibleRows(8),start=selected>=visible?selected-visible+1:0;if(names.count>visible)start=MIN(start,names.count-visible);NSUInteger end=MIN(names.count,start+visible);if(start)fprintf(stdout,"\033[38;2;107;114;128m  ... %lu files above ...\033[0m\n",(unsigned long)start);for(NSUInteger i=start;i<end;i++){NSString *file=names[i];BOOL highlighted=selected==i,isCurrent=[file isEqual:current],valid=TConfigProfileIsValid(file);NSString *state=!valid?@"INVALID":(isCurrent?@"CURRENT":@"SAVED");NSString *action=!valid?@"repair JSON before selecting":(isCurrent?@"open settings":@"select and open settings");fputs(highlighted?"\033[48;2;43;52;69m\033[38;2;238;241;245m":"\033[38;2;216;222;233m",stdout);fprintf(stdout," %c  %-8s  %-28.28s  %s\033[0m\n",highlighted?'>':' ',state.UTF8String,file.UTF8String,action.UTF8String);}if(end<names.count)fprintf(stdout,"\033[38;2;107;114;128m  ... %lu files below ...\033[0m\n",(unsigned long)(names.count-end));
    fputs("\n\033[38;2;107;114;128m  ENTER select/open   N new   R rename   D delete   ESC/Q quit\033[0m",stdout);if(message.length)fprintf(stdout,"\n\033[38;2;152;195;121m  %s\033[0m",message.UTF8String);fflush(stdout);
}
static BOOL TRunConfigFilesPanel(TConfig *config,struct termios original,struct termios raw,NSString **lastMessage) {
    NSUInteger selected=0;NSString *message=*lastMessage;while(!TMenuInterrupted){NSArray *names=TConfigProfileNames();NSUInteger count=names.count;if(!count){[config ensureEditableFile];names=TConfigProfileNames();count=names.count;}NSString *current=TActiveConfigName(config);NSUInteger currentIndex=[names indexOfObject:current];if(selected>=count)selected=currentIndex==NSNotFound?0:currentIndex;TDrawConfigFilesHome(names,selected,config,message);unsigned char key=0;NSInteger direction=0;if(!TReadMenuKey(&key,&direction))continue;if(key=='q'||key=='Q'){*lastMessage=message;return NO;}if(key=='j'||key=='J')selected=count?(selected+1)%count:0;else if(key=='k'||key=='K')selected=count?(selected+count-1)%count:0;else if((key=='\r'||key=='\n')&&count){NSString *file=names[selected];if(!TConfigProfileIsValid(file)){message=[NSString stringWithFormat:@"[ INVALID JSON ] %@",file];continue;}if(![file isEqual:current])message=TUseConfigNamed(file,config);*lastMessage=message;return YES;}else if(key=='n'||key=='N'){NSString *name=TConfigPrompt(original,raw,@"new config filename (.json optional): ");message=name.length?TSaveConfigNamed(name,config):@"CANCELLED";if([message hasPrefix:@"[ CREATED"]){*lastMessage=message;return YES;}}else if((key=='r'||key=='R')&&count){NSString *oldName=names[selected];NSString *name=TConfigPrompt(original,raw,[NSString stringWithFormat:@"rename %@ to (.json optional): ",oldName]);message=name.length?TRenameConfig(oldName,name,config):@"CANCELLED";}else if((key=='d'||key=='D')&&count){NSString *name=names[selected];NSString *answer=TConfigPrompt(original,raw,[NSString stringWithFormat:@"delete %@? [y/N]: ",name]);message=[answer.lowercaseString isEqual:@"y"]?TDeleteConfig(name,config):@"CANCELLED";}}
    *lastMessage=message;return NO;
}
static NSString *TRunSettingsPanel(TConfig *config,NSDictionary *section) {
    NSUInteger selected=0;NSString *message=nil;while(YES){NSArray *rows=section[@"rows"];selected=MIN(selected,rows.count?rows.count-1:0);NSMutableDictionary *dictionary=TReadActiveConfig(config);fputs("\033[2J\033[H",stdout);fprintf(stdout,"\033[38;2;122;162;247m  TERMATICA CONFIG / %s\033[0m\n\033[38;2;107;114;128m  file  %s\033[0m\n\n",[section[@"title"] UTF8String],TActiveConfigName(config).UTF8String);
        NSUInteger visible=TConfigMenuVisibleRows(7),start=selected>=visible?selected-visible+1:0;if(rows.count>visible)start=MIN(start,rows.count-visible);NSUInteger end=MIN(rows.count,start+visible);if(start)fprintf(stdout,"\033[38;2;107;114;128m  ... %lu settings above ...\033[0m\n",(unsigned long)start);for(NSUInteger i=start;i<end;i++){NSDictionary *row=rows[i];BOOL active=i==selected;NSString *value=TConfigDisplayValue(TConfigValueAtPath(dictionary,row[@"path"]));fputs(active?"\033[48;2;43;52;69m\033[38;2;238;241;245m":"\033[38;2;216;222;233m",stdout);fprintf(stdout," %c  %-24.24s  %-43.43s\033[0m\n",active?'>':' ',[row[@"label"] UTF8String],value.UTF8String);}if(end<rows.count)fprintf(stdout,"\033[38;2;107;114;128m  ... %lu settings below ...\033[0m\n",(unsigned long)(rows.count-end));
        BOOL shortcutRow=rows.count&&[rows[selected][@"type"] isEqual:@"shortcut"];fputs(shortcutRow?"\n\033[38;2;107;114;128m  UP/DOWN move   ENTER record shortcut   ESC/Q back\033[0m":"\n\033[38;2;107;114;128m  UP/DOWN move   LEFT/RIGHT change   ENTER next choice   ESC/Q back\033[0m",stdout);if(message.length)fprintf(stdout,"\n\033[38;2;152;195;121m  %s\033[0m",message.UTF8String);fflush(stdout);unsigned char key=0;NSInteger direction=0;if(!TReadMenuKey(&key,&direction))continue;if(key=='q'||key=='Q')return message;if(!rows.count)continue;if(key=='j'||key=='J')selected=(selected+1)%rows.count;else if(key=='k'||key=='K')selected=(selected+rows.count-1)%rows.count;else if(shortcutRow&&(key=='\r'||key=='\n')){NSString *shortcut=TCaptureConfigShortcut(&message);if(shortcut.length)TChangeConfigSetting(config,rows[selected],1,shortcut,&message);else if(!message.length)message=@"CANCELLED";}else if(shortcutRow&&(key=='h'||key=='H'||key=='l'||key=='L'))message=@"PRESS ENTER TO RECORD";else if(key=='h'||key=='H'||key=='l'||key=='L'||key=='\r'||key=='\n')TChangeConfigSetting(config,rows[selected],direction?:((key=='h'||key=='H')?-1:1),nil,&message);}
}
static int TRunUnifiedConfigCLI(int argc,const char *argv[],TConfig *config) {
    if(argc>=3){NSString *action=[[NSString stringWithUTF8String:argv[2]] lowercaseString];if([action isEqual:@"list"]){NSString *current=TActiveConfigName(config);for(NSString *name in TConfigProfileNames())fprintf(stdout,"%s\t%s\n",!TConfigProfileIsValid(name)?"invalid":([name isEqual:current]?"current":"saved"),name.UTF8String);return 0;}if([action isEqual:@"get"]&&argc==4){id value=TConfigValueAtPath(TReadActiveConfig(config),[NSString stringWithUTF8String:argv[3]]);if(!value)return 1;fprintf(stdout,"%s\n",TConfigDisplayValue(value).UTF8String);return 0;}if([action isEqual:@"set"]&&argc>=5){NSString *path=[NSString stringWithUTF8String:argv[3]];NSMutableArray *parts=[NSMutableArray array];for(int i=4;i<argc;i++)[parts addObject:[NSString stringWithUTF8String:argv[i]]];NSString *input=[parts componentsJoinedByString:@" "];NSMutableDictionary *dictionary=TReadActiveConfig(config);id current=TConfigValueAtPath(dictionary,path),value=nil;BOOL toggle=[path hasPrefix:@"plugins."]||([current isKindOfClass:NSNumber.class]&&CFGetTypeID((__bridge CFTypeRef)current)==CFBooleanGetTypeID())||([current isKindOfClass:NSString.class]&&([@[@"on",@"off",@"true",@"false",@"yes",@"no"] containsObject:[current lowercaseString]]));if(toggle)value=TParseConfigInput(input,@"bool");else{NSData *data=[input dataUsingEncoding:NSUTF8StringEncoding];value=[NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:nil]?:input;}if(!value){fputs("termatica config: expected ON or OFF\n",stderr);return 2;}TConfigSetValueAtPath(dictionary,path,value);NSString *message=nil;if(!TCommitUnifiedConfig(config,dictionary,&message))return 1;id committed=TConfigValueAtPath(TReadActiveConfig(config),path);fprintf(stdout,"%s\t%s\n",path.UTF8String,TConfigDisplayValue(committed).UTF8String);return 0;}NSString *result=nil;if([action isEqual:@"create"]&&argc==4)result=TSaveConfigNamed([NSString stringWithUTF8String:argv[3]],config);else if([action isEqual:@"use"]&&argc==4)result=TUseConfigNamed([NSString stringWithUTF8String:argv[3]],config);else if([action isEqual:@"rename"]&&argc==5)result=TRenameConfig([NSString stringWithUTF8String:argv[3]],[NSString stringWithUTF8String:argv[4]],config);else if([action isEqual:@"delete"]&&argc==4)result=TDeleteConfig([NSString stringWithUTF8String:argv[3]],config);else{fputs("usage: termatica config [list|get PATH|set PATH VALUE|create NAME|use NAME|rename OLD NEW|delete NAME]\n",stderr);return 2;}fprintf(stdout,"%s\n",result.UTF8String);return [result containsString:@"FAILED"]||[result containsString:@"INVALID"]||[result containsString:@"NOT FOUND"]||[result containsString:@"EXISTS"]||[result containsString:@"REQUIRED"]?1:0;}
    struct termios original;if(!isatty(STDIN_FILENO)||!isatty(STDOUT_FILENO)||tcgetattr(STDIN_FILENO,&original)!=0){fputs("termatica config requires a terminal; use 'termatica config-file' for JSON or config subcommands for scripts.\n",stderr);return 2;}struct termios raw=original;raw.c_lflag&=~(ICANON|ECHO);raw.c_iflag&=~(IXON|ICRNL);raw.c_cc[VMIN]=1;raw.c_cc[VTIME]=0;tcsetattr(STDIN_FILENO,TCSAFLUSH,&raw);void(*previous)(int)=signal(SIGINT,TMenuSignal);TMenuInterrupted=0;NSString *message=nil;fputs("\033[?25l",stdout);
    while(!TMenuInterrupted&&TRunConfigFilesPanel(config,original,raw,&message)){NSArray *sections=TUnifiedConfigSections(config);NSUInteger selected=0;BOOL backToFiles=NO;while(!TMenuInterrupted&&!backToFiles){NSUInteger count=sections.count;selected=MIN(selected,count-1);TDrawUnifiedRoot(sections,selected,config,message);unsigned char key=0;NSInteger direction=0;if(!TReadMenuKey(&key,&direction))continue;if(key=='q'||key=='Q')backToFiles=YES;else if(key=='j'||key=='J')selected=(selected+1)%count;else if(key=='k'||key=='K')selected=(selected+count-1)%count;else if(key=='\r'||key=='\n')message=TRunSettingsPanel(config,sections[selected]);}}
    tcsetattr(STDIN_FILENO,TCSAFLUSH,&original);signal(SIGINT,previous);fputs("\033[?25h\033[0m\n",stdout);return TMenuInterrupted?130:0;
}

static NSDictionary *TModuleItemNamed(NSString *identifier) {for(NSDictionary *item in TModuleItems())if([item[@"id"] isEqual:identifier])return item;return nil;}
static void TInstallConfiguredPlugins(TConfig *config,BOOL startupOnly) {
    // Native features require their installation markers and prompt script
    // before the first PTY and window. Leave optional integrations deferred.
    NSArray *builtins=@[@"hyprland-layout",@"borderless-window",@"unicode-rendering",
                        @"osc-integration",@"hidden-path"];
    BOOL changed=NO;
    for(NSString *identifier in startupOnly?builtins:config.pluginStates.allKeys){
        if(!TConfigBool(config.pluginStates[identifier],NO)||[config isPluginInstalled:identifier])continue;
        NSDictionary *item=TModuleItemNamed(identifier);if(![item[@"kind"] isEqual:@"plugins"])continue;
        NSError *error=nil;
        if(TInstallModule(item,config,&error))changed=YES;
        else TLog(@"configured plugin %@ could not be installed: %@",identifier,error.localizedDescription);
    }
    if(startupOnly&&changed)[config reload];
}

static int TRunEditorCLI(int argc,const char *argv[]) {
    NSDictionary *editors=@{@"vim":@[@"vim"],@"vi":@[@"vim"],@"nvim":@[@"nvim"],@"emacs":@[@"emacs",@"-nw"],@"nano":@[@"nano"],@"micro":@[@"micro"],@"hx":@[@"hx"],@"helix":@[@"hx"]};
    if(argc<3||!strcmp(argv[2],"list")){fputs("Terminal editors: vim, nvim, emacs, nano, micro, hx\nUsage: termatica editor <name> [file ...]\n",stdout);return argc<3?2:0;}
    NSString *name=[[NSString stringWithUTF8String:argv[2]] lowercaseString];NSArray<NSString *> *prefix=editors[name];if(!prefix){fprintf(stderr,"termatica: unsupported editor: %s\n",argv[2]);return 2;}
    NSUInteger extra=(NSUInteger)MAX(0,argc-3),count=prefix.count+extra;char **editorArgv=calloc(count+1,sizeof(char *));for(NSUInteger i=0;i<prefix.count;i++)editorArgv[i]=(char *)prefix[i].UTF8String;for(NSUInteger i=0;i<extra;i++)editorArgv[prefix.count+i]=(char *)argv[3+i];editorArgv[count]=NULL;execvp(editorArgv[0],editorArgv);fprintf(stderr,"termatica: %s is not installed or not in PATH\n",editorArgv[0]);free(editorArgv);return 127;
}

static int TRunSystemMonitorCLI(int argc,const char *argv[]) {
    BOOL once=argc==3&&!strcmp(argv[2],"--once");if(argc>2&&!once){fputs("termatica system-monitor: expected no arguments or --once\n",stderr);return 2;}
    NSString *script=[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"SystemMonitor/system-monitor.zsh"];
    if(![NSFileManager.defaultManager isReadableFileAtPath:script]){fprintf(stderr,"termatica system-monitor: monitor resource is missing at %s\n",script.fileSystemRepresentation);return 1;}
    const char *zsh="/bin/zsh";char *arguments[4]={(char *)zsh,(char *)script.fileSystemRepresentation,once?"--once":NULL,NULL};execv(zsh,arguments);fprintf(stderr,"termatica system-monitor: could not launch: %s\n",strerror(errno));return 1;
}

static NSString *TCompletionScript(NSString *shell) {
    NSString *commands=@"ssh automation system-monitor monitor benchmark bench config config-file update reload editor run completions help version sm a b c cf u r e x h v",*configActions=@"list get set create use rename delete",*sshActions=@"list add set show rename remove connect command check split tile config known-hosts keys keygen help",*editors=@"vim nvim emacs nano micro hx";
    if([shell isEqual:@"zsh"])return [NSString stringWithFormat:@"#compdef termatica t\nlocal -a commands\ncommands=(%@)\nif (( CURRENT == 2 )); then compadd -- $commands; return; fi\ncase $words[2] in\n  ssh) (( CURRENT == 3 )) && _values 'action' %@ ;;\n  automation|a) (( CURRENT == 3 )) && _values 'action' status new-tab new-window close split focus send run key activate recipe ;;\n  benchmark|bench|b) (( CURRENT == 3 )) && _values 'scope' all a ;;\n  config|c) (( CURRENT == 3 )) && _values 'action' %@ ;;\n  config-file|cf) (( CURRENT == 3 )) && _values 'action' path ;;\n  update|u) (( CURRENT == 3 )) && _values 'action' check ;;\n  editor|e) (( CURRENT == 3 )) && _values 'editor' %@ || _files ;;\n  completions) _values 'shell' zsh bash fish install path ;;\nesac\n",commands,sshActions,configActions,editors];
    if([shell isEqual:@"bash"])return [NSString stringWithFormat:@"_termatica_complete() {\n  local cur=\"${COMP_WORDS[COMP_CWORD]}\" command=\"${COMP_WORDS[1]}\" words=\"%@\"\n  if (( COMP_CWORD == 1 )); then COMPREPLY=( $(compgen -W \"$words\" -- \"$cur\") ); return; fi\n  case \"$command\" in\n    ssh) words=\"%@\" ;;\n    automation|a) words=\"status new-tab new-window close split focus send run key activate recipe\" ;;\n    benchmark|bench|b) words=\"all a\" ;;\n    config|c) words=\"%@\" ;;\n    config-file|cf) words=\"path\" ;;\n    update|u) words=\"check\" ;;\n    editor|e) words=\"%@\" ;;\n    completions) words=\"zsh bash fish install path\" ;;\n  esac\n  COMPREPLY=( $(compgen -W \"$words\" -- \"$cur\") )\n}\ncomplete -F _termatica_complete termatica t\n",commands,sshActions,configActions,editors];
    if([shell isEqual:@"fish"])return [NSString stringWithFormat:@"for __termaticacmd in termatica t\ncomplete -c $__termaticacmd -f -n 'not __fish_seen_subcommand_from %@' -a '%@'\ncomplete -c $__termaticacmd -f -n '__fish_seen_subcommand_from ssh' -a '%@'\ncomplete -c $__termaticacmd -f -n '__fish_seen_subcommand_from automation a' -a 'status new-tab new-window close split focus send run key activate recipe'\ncomplete -c $__termaticacmd -f -n '__fish_seen_subcommand_from benchmark bench b' -a 'all a'\ncomplete -c $__termaticacmd -f -n '__fish_seen_subcommand_from config c' -a '%@'\ncomplete -c $__termaticacmd -f -n '__fish_seen_subcommand_from config-file cf' -a 'path'\ncomplete -c $__termaticacmd -f -n '__fish_seen_subcommand_from update u' -a 'check'\ncomplete -c $__termaticacmd -f -n '__fish_seen_subcommand_from editor e' -a '%@'\ncomplete -c $__termaticacmd -f -n '__fish_seen_subcommand_from completions' -a 'zsh bash fish install path'\nend\n",commands,commands,sshActions,configActions,editors];
    return nil;
}
static NSString *TZshCompletionBootstrap(void) {
    return @"typeset -g _termatica_completion_dir=\"${${(%):-%N}:A:h}\"\n"
           @"fpath=(\"$_termatica_completion_dir\" $fpath)\n"
           @"autoload -Uz compinit\n"
           @"if (( ! $+functions[compdef] )); then compinit -i; fi\n"
           @"autoload -Uz _termatica\n"
           @"compdef _termatica termatica t\n"
           @"unset _termatica_completion_dir\n";
}
static BOOL TAppendCompletionHook(NSString *path,NSString *marker,NSString *line) {
    NSDictionary *attributes=[NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];NSNumber *permissions=attributes[NSFilePosixPermissions]?:@0644;
    NSData *existingData=[NSData dataWithContentsOfFile:path];NSString *existing=existingData?[[NSString alloc]initWithData:existingData encoding:NSUTF8StringEncoding]:@"";
    if([existing containsString:marker])return YES;
    NSMutableString *next=[existing mutableCopy]?:[NSMutableString string];if(next.length&&![next hasSuffix:@"\n"])[next appendString:@"\n"];[next appendFormat:@"\n%@\n%@\n",marker,line];
    NSError *error=nil;BOOL ok=[[next dataUsingEncoding:NSUTF8StringEncoding] writeToFile:path options:NSDataWritingAtomic error:&error];if(ok)[NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions:permissions} ofItemAtPath:path error:nil];return ok;
}
static BOOL TInstallCompletionFiles(NSString *root,BOOL integrateShell) {
    NSDictionary *files=@{@"_termatica":TCompletionScript(@"zsh"),@"termatica.zsh":TZshCompletionBootstrap(),@"termatica.bash":TCompletionScript(@"bash"),@"termatica.fish":TCompletionScript(@"fish")};
    for(NSString *name in files){NSString *path=[root stringByAppendingPathComponent:name];if(![[files[name] dataUsingEncoding:NSUTF8StringEncoding] writeToFile:path options:NSDataWritingAtomic error:nil])return NO;[NSFileManager.defaultManager setAttributes:@{NSFilePosixPermissions:@0644} ofItemAtPath:path error:nil];}
    if(!integrateShell)return YES;
    NSString *shell=[NSProcessInfo.processInfo.environment[@"SHELL"] lastPathComponent].lowercaseString;
    if([shell containsString:@"zsh"]){NSString *line=@"[ -r \"$HOME/.config/termatica/completions/termatica.zsh\" ] && source \"$HOME/.config/termatica/completions/termatica.zsh\"";if(!TAppendCompletionHook([NSHomeDirectory() stringByAppendingPathComponent:@".zshrc"],@"# Termatica completions",line))return NO;}
    else if([shell containsString:@"bash"]){NSString *line=@"[ -r \"$HOME/.config/termatica/completions/termatica.bash\" ] && source \"$HOME/.config/termatica/completions/termatica.bash\"";if(!TAppendCompletionHook([NSHomeDirectory() stringByAppendingPathComponent:@".bashrc"],@"# Termatica completions",line))return NO;}
    else if([shell containsString:@"fish"]){NSString *fishRoot=[NSHomeDirectory() stringByAppendingPathComponent:@".config/fish/completions"];[NSFileManager.defaultManager createDirectoryAtPath:fishRoot withIntermediateDirectories:YES attributes:nil error:nil];NSData *fish=[files[@"termatica.fish"] dataUsingEncoding:NSUTF8StringEncoding];if(![fish writeToFile:[fishRoot stringByAppendingPathComponent:@"termatica.fish"] options:NSDataWritingAtomic error:nil])return NO;}
    return YES;
}
static int TRunCompletionsCLI(int argc,const char *argv[]) {
    if(argc<3){fputs("usage: termatica completions [zsh|bash|fish|install|path]\n",stderr);return 2;}NSString *action=[[NSString stringWithUTF8String:argv[2]] lowercaseString],*root=TEnsureDirectory(@"completions");if([action isEqual:@"path"]){fprintf(stdout,"%s\n",root.fileSystemRepresentation);return 0;}if([action isEqual:@"install"]){BOOL isolated=getenv("TERMATICA_CONFIG_DIR")!=NULL;if(!TInstallCompletionFiles(root,!isolated)){fputs("termatica completions: installation failed\n",stderr);return 1;}fprintf(stdout,"installed completions in %s%s\n",root.fileSystemRepresentation,isolated?"":" and activated them for the current shell family");return 0;}NSString *script=TCompletionScript(action);if(!script){fputs("termatica completions: expected zsh, bash, fish, install or path\n",stderr);return 2;}fputs(script.UTF8String,stdout);return 0;
}

static NSString *TCurrentVersion(void) {NSString *version=NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"];return [version isKindOfClass:NSString.class]?version:@"0.0.0";}
static NSComparisonResult TCompareVersions(NSString *left,NSString *right) {NSString *a=[left hasPrefix:@"v"]?[left substringFromIndex:1]:left,*b=[right hasPrefix:@"v"]?[right substringFromIndex:1]:right;return [a compare:b options:NSNumericSearch];}
static NSData *TRunTaskOutput(NSString *executable,NSArray<NSString *> *arguments,NSString *directory,int *status,NSError **error) {
    NSTask *task=[NSTask new];task.executableURL=[NSURL fileURLWithPath:executable];task.arguments=arguments;if(directory.length)task.currentDirectoryURL=[NSURL fileURLWithPath:directory];NSPipe *pipe=[NSPipe pipe];task.standardOutput=pipe;task.standardError=NSFileHandle.fileHandleWithNullDevice;
    if(![task launchAndReturnError:error]){if(status)*status=-1;return nil;}NSData *data=[pipe.fileHandleForReading readDataToEndOfFile];[task waitUntilExit];if(status)*status=task.terminationStatus;return data;
}
static BOOL TRunTask(NSString *executable,NSArray<NSString *> *arguments,NSString *directory,NSError **error) {int status=0;TRunTaskOutput(executable,arguments,directory,&status,error);if(status==0)return YES;if(error&&!*error)*error=[NSError errorWithDomain:@"TermaticaUpdate" code:status userInfo:@{NSLocalizedDescriptionKey:[NSString stringWithFormat:@"%@ exited with status %d",executable.lastPathComponent,status]}];return NO;}
static NSDictionary *TLatestRelease(NSString *repository,NSError **error) {
    const char *override=getenv("TERMATICA_UPDATE_API");NSString *url=override&&*override?[NSString stringWithUTF8String:override]:[NSString stringWithFormat:@"https://api.github.com/repos/%@/releases/latest",repository];
    int status=0;NSData *data=TRunTaskOutput(@"/usr/bin/curl",@[@"-fsSL",@"--connect-timeout",@"4",@"--max-time",@"15",@"-H",@"Accept: application/vnd.github+json",@"-H",@"X-GitHub-Api-Version: 2022-11-28",@"-A",@"Termatica-Updater",url],nil,&status,error);
    if(status!=0||!data.length){if(error&&!*error)*error=[NSError errorWithDomain:@"TermaticaUpdate" code:status userInfo:@{NSLocalizedDescriptionKey:@"could not reach the GitHub release service"}];return nil;}id value=[NSJSONSerialization JSONObjectWithData:data options:0 error:error];if(![value isKindOfClass:NSDictionary.class]||![value[@"tag_name"] isKindOfClass:NSString.class]){if(error&&!*error)*error=[NSError errorWithDomain:@"TermaticaUpdate" code:2 userInfo:@{NSLocalizedDescriptionKey:@"GitHub returned invalid release metadata"}];return nil;}return value;
}
static NSDictionary *TReleaseAsset(NSDictionary *release,NSString *name) {for(NSDictionary *asset in [release[@"assets"] isKindOfClass:NSArray.class]?release[@"assets"]:@[])if([asset[@"name"] isEqual:name])return asset;return nil;}
static NSString *TReleaseSigningRequirement(void) {return @"=certificate leaf = H\"f95605c333732a3aa6c9fcd24e1170b03b19dce7\" and identifier \"com.termatica.Termatica\"";}
static NSString *TSHA256(NSString *path,NSError **error) {int status=0;NSData *data=TRunTaskOutput(@"/usr/bin/shasum",@[@"-a",@"256",path],nil,&status,error);if(status!=0||!data.length)return nil;NSString *output=[[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding];return [[[output componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet] firstObject] lowercaseString];}
static BOOL TArchiveIsBounded(NSString *path,NSError **error) {
    int status=0;NSData *data=TRunTaskOutput(@"/usr/bin/zipinfo",@[@"-l",path],nil,&status,error);if(status!=0||!data.length)return NO;NSString *listing=[[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding];NSUInteger entries=0;unsigned long long expanded=0;
    for(NSString *line in [listing componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]){NSArray *raw=[line componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet];NSMutableArray *fields=[NSMutableArray array];for(NSString *field in raw)if(field.length)[fields addObject:field];if(fields.count<10||![fields[1] isEqual:@"2.1"])continue;entries++;expanded+=[fields[3] longLongValue];NSString *name=fields.lastObject;if(name.isAbsolutePath||[[name pathComponents] containsObject:@".."]||entries>4096||expanded>268435456ULL){if(error)*error=[NSError errorWithDomain:@"TermaticaUpdate" code:3 userInfo:@{NSLocalizedDescriptionKey:@"release archive exceeds safety limits"}];return NO;}}
    return entries>0;
}
static int TRunUpdateCLI(int argc,const char *argv[],TConfig *config) {
    BOOL checkOnly=argc>=3&&(!strcmp(argv[2],"check")||!strcmp(argv[2],"--check"));NSError *error=nil;fprintf(stdout,"Checking GitHub for Termatica updates...\n");NSDictionary *release=TLatestRelease(config.updateRepository,&error);if(!release){fprintf(stderr,"termatica update: %s\n",(error.localizedDescription?:@"update check failed").UTF8String);return 1;}
    NSString *tag=release[@"tag_name"],*current=TCurrentVersion();if(TCompareVersions(tag,current)!=NSOrderedDescending){fprintf(stdout,"Termatica %s is current. Latest GitHub release: %s.\n",current.UTF8String,tag.UTF8String);return 0;}fprintf(stdout,"Update available: %s -> %s\n",current.UTF8String,tag.UTF8String);if(checkOnly)return 10;
    NSDictionary *asset=TReleaseAsset(release,@"Termatica-macOS-universal.zip");NSString *download=[asset[@"browser_download_url"] isKindOfClass:NSString.class]?asset[@"browser_download_url"]:nil,*digest=[asset[@"digest"] isKindOfClass:NSString.class]?asset[@"digest"]:nil;NSString *expected=[digest hasPrefix:@"sha256:"]?[[digest substringFromIndex:7] lowercaseString]:@"";NSCharacterSet *hex=[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"];if(!download.length||expected.length!=64||[expected rangeOfCharacterFromSet:hex.invertedSet].location!=NSNotFound){fputs("termatica update: release is missing valid ZIP metadata or a SHA-256 digest\n",stderr);return 1;}
    NSString *temporary=[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"termatica-update-%@",NSUUID.UUID.UUIDString]];if(![NSFileManager.defaultManager createDirectoryAtPath:temporary withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:&error]){fprintf(stderr,"termatica update: %s\n",error.localizedDescription.UTF8String);return 1;}NSString *zip=[temporary stringByAppendingPathComponent:@"Termatica.zip"],*unpacked=[temporary stringByAppendingPathComponent:@"unpacked"];fprintf(stdout,"Downloading %s...\n",tag.UTF8String);
    NSMutableArray *curl=[@[@"-fL",@"--connect-timeout",@"5",@"--max-time",@"120",@"--max-filesize",@"67108864",@"-A",@"Termatica-Updater"] mutableCopy];if(![download hasPrefix:@"file://"])[curl addObjectsFromArray:@[@"--proto",@"=https",@"--tlsv1.2"]];[curl addObjectsFromArray:@[@"-o",zip,download]];BOOL ok=TRunTask(@"/usr/bin/curl",curl,nil,&error);NSString *actual=ok?TSHA256(zip,&error):nil;if(!ok||![actual isEqual:expected]||!TArchiveIsBounded(zip,&error)){fprintf(stderr,"termatica update: %s\n",(error.localizedDescription?:@"download checksum did not match or archive was unsafe").UTF8String);[NSFileManager.defaultManager removeItemAtPath:temporary error:nil];return 1;}
    [NSFileManager.defaultManager createDirectoryAtPath:unpacked withIntermediateDirectories:YES attributes:nil error:nil];if(!TRunTask(@"/usr/bin/ditto",@[@"-x",@"-k",zip,unpacked],nil,&error)){fprintf(stderr,"termatica update: %s\n",error.localizedDescription.UTF8String);[NSFileManager.defaultManager removeItemAtPath:temporary error:nil];return 1;}NSString *source=[unpacked stringByAppendingPathComponent:@"Termatica.app"];NSDictionary *info=[NSDictionary dictionaryWithContentsOfFile:[source stringByAppendingPathComponent:@"Contents/Info.plist"]];NSString *bundleID=info[@"CFBundleIdentifier"],*version=info[@"CFBundleShortVersionString"];if(![bundleID isEqual:@"com.termatica.Termatica"]||TCompareVersions(version,current)!=NSOrderedDescending||TCompareVersions(version,tag)!=NSOrderedSame){fputs("termatica update: downloaded app identity or version is invalid\n",stderr);[NSFileManager.defaultManager removeItemAtPath:temporary error:nil];return 1;}NSMutableArray<NSString *> *signatureArguments=[@[@"--verify",@"--deep",@"--strict"] mutableCopy];if(![download hasPrefix:@"file://"])[signatureArguments addObjectsFromArray:@[@"-R",TReleaseSigningRequirement()]];[signatureArguments addObject:source];if(!TRunTask(@"/usr/bin/codesign",signatureArguments,nil,&error)){fprintf(stderr,"termatica update: signature verification failed: %s\n",error.localizedDescription.UTF8String);[NSFileManager.defaultManager removeItemAtPath:temporary error:nil];return 1;}
    const char *targetOverride=getenv("TERMATICA_UPDATE_DESTINATION");NSString *target=targetOverride&&*targetOverride?[NSString stringWithUTF8String:targetOverride]:([NSBundle.mainBundle.bundlePath.pathExtension.lowercaseString isEqual:@"app"]&&[NSBundle.mainBundle.bundlePath hasPrefix:@"/Applications/"]?NSBundle.mainBundle.bundlePath:@"/Applications/Termatica.app");NSString *parent=target.stringByDeletingLastPathComponent,*token=NSUUID.UUID.UUIDString,*stage=[parent stringByAppendingPathComponent:[NSString stringWithFormat:@".Termatica-update-%@.app",token]],*backup=[parent stringByAppendingPathComponent:[NSString stringWithFormat:@".Termatica-backup-%@.app",token]];
    if(!TRunTask(@"/usr/bin/ditto",@[source,stage],nil,&error)){fprintf(stderr,"termatica update: cannot stage app in %s: %s\n",parent.fileSystemRepresentation,error.localizedDescription.UTF8String);[NSFileManager.defaultManager removeItemAtPath:temporary error:nil];return 1;}NSFileManager *fm=NSFileManager.defaultManager;BOOL hadTarget=[fm fileExistsAtPath:target];if(hadTarget&&![fm moveItemAtPath:target toPath:backup error:&error])ok=NO;else if(![fm moveItemAtPath:stage toPath:target error:&error]){ok=NO;if(hadTarget)[fm moveItemAtPath:backup toPath:target error:nil];}else{ok=YES;if(hadTarget)[fm removeItemAtPath:backup error:nil];}
    [fm removeItemAtPath:temporary error:nil];if(!ok){fprintf(stderr,"termatica update: install failed: %s\n",(error.localizedDescription?:@"could not replace the application").UTF8String);return 1;}fprintf(stdout,"Updated Termatica to %s at %s. Restart the app to use it.\n",tag.UTF8String,target.fileSystemRepresentation);return 0;
}

static NSString *TSSHProfilesPath(void){return [TConfigDirectoryPath() stringByAppendingPathComponent:@"ssh-hosts.json"];}
static BOOL TSSHSafeToken(NSString *value,NSString *extra){if(![value isKindOfClass:NSString.class]||!value.length||value.length>512)return NO;NSMutableCharacterSet *allowed=[[NSCharacterSet alphanumericCharacterSet] mutableCopy];[allowed addCharactersInString:[@"._-" stringByAppendingString:extra?:@""]];return [value rangeOfCharacterFromSet:allowed.invertedSet].location==NSNotFound;}
static NSMutableDictionary *TSSHReadStore(void){NSDictionary *raw=TReadJSONDictionaryAtPath(TSSHProfilesPath());NSDictionary *profiles=[raw[@"profiles"] isKindOfClass:NSDictionary.class]?raw[@"profiles"]:@{};return [@{@"schemaVersion":@1,@"profiles":[profiles mutableCopy]} mutableCopy];}
static BOOL TSSHWriteStore(NSDictionary *store,NSError **error){NSFileManager *fm=NSFileManager.defaultManager;[fm createDirectoryAtPath:TConfigDirectoryPath() withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:nil];NSData *data=[NSJSONSerialization dataWithJSONObject:store options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:error];BOOL ok=data&&[data writeToFile:TSSHProfilesPath() options:NSDataWritingAtomic error:error];if(ok)[fm setAttributes:@{NSFilePosixPermissions:@0600} ofItemAtPath:TSSHProfilesPath() error:nil];return ok;}
static NSArray<NSString *> *TSSHManagedNames(void){NSDictionary *profiles=TSSHReadStore()[@"profiles"];return [profiles.allKeys sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];}
static NSArray<NSString *> *TSSHConfigAliases(void){NSMutableSet<NSString *> *aliases=[NSMutableSet set];NSMutableArray<NSString *> *files=[NSMutableArray arrayWithObject:[NSHomeDirectory() stringByAppendingPathComponent:@".ssh/config"]];NSString *fragments=[NSHomeDirectory() stringByAppendingPathComponent:@".ssh/config.d"];for(NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:fragments error:nil]?:@[])[files addObject:[fragments stringByAppendingPathComponent:name]];for(NSString *path in files){NSString *content=[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];for(NSString *line in [content componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]){NSString *trim=[line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet],*lower=trim.lowercaseString;if(![lower hasPrefix:@"host "]&&![lower hasPrefix:@"host\t"])continue;NSArray *parts=[trim componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet];for(NSUInteger index=1;index<parts.count;index++){NSString *name=parts[index];if(name.length&&![name containsString:@"*"]&&![name containsString:@"?"]&&![name hasPrefix:@"!"])[aliases addObject:name];}}}return [aliases.allObjects sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];}
static NSString *TSSHProfileTarget(NSDictionary *profile){NSString *host=profile[@"host"],*user=profile[@"user"];return user.length?[NSString stringWithFormat:@"%@@%@",user,host]:host;}
static NSArray<NSString *> *TSSHArguments(NSDictionary *profile,NSArray<NSString *> *extra){NSMutableArray<NSString *> *args=[NSMutableArray array];NSNumber *port=profile[@"port"];NSString *identity=profile[@"identityFile"],*jump=profile[@"proxyJump"];if(port)[args addObjectsFromArray:@[@"-p",port.stringValue]];if(identity.length)[args addObjectsFromArray:@[@"-i",identity.stringByExpandingTildeInPath]];if(jump.length)[args addObjectsFromArray:@[@"-J",jump]];for(NSString *spec in profile[@"localForwards"]?:@[])[args addObjectsFromArray:@[@"-L",spec]];for(NSString *spec in profile[@"remoteForwards"]?:@[])[args addObjectsFromArray:@[@"-R",spec]];for(NSString *spec in profile[@"dynamicForwards"]?:@[])[args addObjectsFromArray:@[@"-D",spec]];NSDictionary *options=[profile[@"options"] isKindOfClass:NSDictionary.class]?profile[@"options"]:@{};for(NSString *key in [options.allKeys sortedArrayUsingSelector:@selector(compare:)])[args addObjectsFromArray:@[@"-o",[NSString stringWithFormat:@"%@=%@",key,options[key]]]];[args addObject:TSSHProfileTarget(profile)];if(extra.count)[args addObjectsFromArray:extra];return args;}
static NSString *TSSHShellCommand(NSDictionary *profile,NSArray<NSString *> *extra){NSMutableArray *parts=[NSMutableArray arrayWithObject:@"/usr/bin/ssh"];for(NSString *argument in TSSHArguments(profile,extra))[parts addObject:TShellQuote(argument)];return [parts componentsJoinedByString:@" "];}
static NSDictionary *TSSHProfileForName(NSString *name){NSDictionary *profile=TSSHReadStore()[@"profiles"][name];return [profile isKindOfClass:NSDictionary.class]?profile:nil;}
static NSString *TLaunchRecipesPath(void){return [TConfigDirectoryPath() stringByAppendingPathComponent:@"launch-recipes.json"];}
static NSMutableDictionary *TLaunchRecipeStore(void){NSDictionary *raw=TReadJSONDictionaryAtPath(TLaunchRecipesPath());NSDictionary *recipes=[raw[@"recipes"] isKindOfClass:NSDictionary.class]?raw[@"recipes"]:@{};return [@{@"schemaVersion":@1,@"recipes":[recipes mutableCopy]} mutableCopy];}
static BOOL TWriteLaunchRecipeStore(NSDictionary *store,NSError **error){NSFileManager *fm=NSFileManager.defaultManager;[fm createDirectoryAtPath:TConfigDirectoryPath() withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:nil];NSData *data=[NSJSONSerialization dataWithJSONObject:store options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:error];BOOL ok=data&&[data writeToFile:TLaunchRecipesPath() options:NSDataWritingAtomic error:error];if(ok)[fm setAttributes:@{NSFilePosixPermissions:@0600} ofItemAtPath:TLaunchRecipesPath() error:nil];return ok;}
static NSDictionary *TLaunchRecipeNamed(NSString *name){NSDictionary *recipe=TLaunchRecipeStore()[@"recipes"][name];return [recipe isKindOfClass:NSDictionary.class]?recipe:nil;}
static NSArray<NSString *> *TLaunchRecipeCommands(NSDictionary *recipe,NSString **failure){NSArray *profiles=[recipe[@"profiles"] isKindOfClass:NSArray.class]?recipe[@"profiles"]:@[];if(!profiles.count||profiles.count>9){if(failure)*failure=@"recipe must contain 1 to 9 SSH profiles";return nil;}NSMutableArray *commands=[NSMutableArray array];NSUInteger total=0;for(id value in profiles){if(![value isKindOfClass:NSString.class]||!TSafeIdentifier(value)){if(failure)*failure=@"recipe contains an invalid SSH profile name";return nil;}NSDictionary *profile=TSSHProfileForName(value);if(!profile){if(failure)*failure=[NSString stringWithFormat:@"SSH profile '%@' does not exist",value];return nil;}NSString *command=TSSHShellCommand(profile,@[]);total+=command.length;if(command.length>4096||total>6000){if(failure)*failure=@"recipe commands exceed the local automation packet limit";return nil;}[commands addObject:command];}return commands;}
static NSString *TSSHSaveProfile(NSString *name,NSDictionary *profile,BOOL replace){if(!TSafeIdentifier(name))return @"invalid profile name";NSString *host=profile[@"host"],*user=profile[@"user"],*jump=profile[@"proxyJump"],*identity=profile[@"identityFile"];NSInteger port=[profile[@"port"] integerValue];if(!TSSHSafeToken(host,@":[]%")||(user.length&&!TSSHSafeToken(user,@""))||(jump.length&&!TSSHSafeToken(jump,@"@:[]%"))||(port<1||port>65535)||(identity.length&&[identity rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound))return @"invalid host, user, port, jump host, or identity path";for(NSString *key in @[@"localForwards",@"remoteForwards",@"dynamicForwards"])for(NSString *spec in profile[key]?:@[])if(!TSSHSafeToken(spec,@":[]%@"))return @"invalid forwarding specification";NSDictionary *options=profile[@"options"]?:@{};for(NSString *key in options)if(!TSSHSafeToken(key,@"")||![options[key] isKindOfClass:NSString.class]||[options[key] rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound)return @"invalid OpenSSH option";NSMutableDictionary *store=TSSHReadStore(),*profiles=store[@"profiles"];if(profiles[name]&&!replace)return @"profile already exists; use ssh set to replace it";profiles[name]=profile;NSError *error=nil;if(!TSSHWriteStore(store,&error))return error.localizedDescription?:@"could not save profile";return nil;}
static NSDictionary *TSSHProfileFromArguments(int argc,const char *argv[],int start,NSString **failure){if(start>=argc){*failure=@"host is required";return nil;}NSString *host=[NSString stringWithUTF8String:argv[start++]],*user=@"",*identity=@"",*jump=@"";NSInteger port=22;NSMutableArray *local=[NSMutableArray array],*remote=[NSMutableArray array],*dynamic=[NSMutableArray array];NSMutableDictionary *options=[NSMutableDictionary dictionary];while(start<argc){NSString *flag=[NSString stringWithUTF8String:argv[start++]];if(start>=argc){*failure=[NSString stringWithFormat:@"%@ requires a value",flag];return nil;}NSString *value=[NSString stringWithUTF8String:argv[start++]];if([flag isEqual:@"--user"]||[flag isEqual:@"-l"])user=value;else if([flag isEqual:@"--port"]||[flag isEqual:@"-p"])port=value.integerValue;else if([flag isEqual:@"--identity"]||[flag isEqual:@"-i"])identity=value;else if([flag isEqual:@"--jump"]||[flag isEqual:@"-J"])jump=value;else if([flag isEqual:@"--local-forward"]||[flag isEqual:@"-L"])[local addObject:value];else if([flag isEqual:@"--remote-forward"]||[flag isEqual:@"-R"])[remote addObject:value];else if([flag isEqual:@"--dynamic-forward"]||[flag isEqual:@"-D"])[dynamic addObject:value];else if([flag isEqual:@"--option"]||[flag isEqual:@"-o"]){NSRange split=[value rangeOfString:@"="];if(split.location==NSNotFound){*failure=@"--option requires KEY=VALUE";return nil;}options[[value substringToIndex:split.location]]=[value substringFromIndex:split.location+1];}else{*failure=[NSString stringWithFormat:@"unknown profile option %@",flag];return nil;}}NSMutableDictionary *profile=[@{@"host":host,@"port":@(port)} mutableCopy];if(user.length)profile[@"user"]=user;if(identity.length)profile[@"identityFile"]=identity;if(jump.length)profile[@"proxyJump"]=jump;if(local.count)profile[@"localForwards"]=local;if(remote.count)profile[@"remoteForwards"]=remote;if(dynamic.count)profile[@"dynamicForwards"]=dynamic;if(options.count)profile[@"options"]=options;return profile;}
static NSString *TSSHPromptValue(struct termios original,struct termios raw,NSString *label,NSString *current){NSString *prompt=current.length?[NSString stringWithFormat:@"%@ [%@]: ",label,current]:[label stringByAppendingString:@": "];NSString *value=TConfigPrompt(original,raw,prompt);return value.length?value:(current?:@"");}
static NSString *TSSHPromptProfile(struct termios original,struct termios raw,NSString *existingName,NSDictionary *existing){NSString *name=TSSHPromptValue(original,raw,@"profile name",existingName),*host=TSSHPromptValue(original,raw,@"host or address",existing[@"host"]),*user=TSSHPromptValue(original,raw,@"user (optional)",existing[@"user"]),*portText=TSSHPromptValue(original,raw,@"port",[existing[@"port"] stringValue]?:@"22"),*identity=TSSHPromptValue(original,raw,@"identity file (optional)",existing[@"identityFile"]),*jump=TSSHPromptValue(original,raw,@"proxy jump (optional)",existing[@"proxyJump"]);NSMutableDictionary *profile=[@{@"host":host,@"port":@(portText.integerValue)} mutableCopy];if(user.length)profile[@"user"]=user;if(identity.length)profile[@"identityFile"]=identity;if(jump.length)profile[@"proxyJump"]=jump;for(NSString *key in @[@"localForwards",@"remoteForwards",@"dynamicForwards",@"options"])if(existing[key])profile[key]=existing[key];NSString *error=TSSHSaveProfile(name,profile,existing!=nil);return error?[NSString stringWithFormat:@"[ FAILED ] %@",error]:[NSString stringWithFormat:@"[ SAVED ] %@",name];}
static int TSSHExecProfile(NSDictionary *profile,NSArray<NSString *> *extra){NSArray<NSString *> *arguments=TSSHArguments(profile,extra);char **values=calloc(arguments.count+2,sizeof(char *));values[0]=(char *)"ssh";for(NSUInteger index=0;index<arguments.count;index++)values[index+1]=(char *)arguments[index].UTF8String;execv("/usr/bin/ssh",values);fprintf(stderr,"termatica ssh: could not start OpenSSH: %s\n",strerror(errno));free(values);return 127;}
static int TRunSSHManager(void){if(!isatty(STDIN_FILENO)||!isatty(STDOUT_FILENO)){fputs("termatica ssh requires a terminal; use 'termatica ssh list' for scripts.\n",stderr);return 2;}struct termios original;if(tcgetattr(STDIN_FILENO,&original)!=0)return 2;struct termios raw=original;raw.c_lflag&=~(ICANON|ECHO);raw.c_iflag&=~(IXON|ICRNL);raw.c_cc[VMIN]=1;raw.c_cc[VTIME]=0;tcsetattr(STDIN_FILENO,TCSAFLUSH,&raw);void(*previous)(int)=signal(SIGINT,TMenuSignal);TMenuInterrupted=0;NSUInteger selected=0;NSString *message=nil;fputs("\033[?25l\033[?1049h",stdout);while(!TMenuInterrupted){NSArray *managed=TSSHManagedNames(),*configured=TSSHConfigAliases();NSMutableArray<NSDictionary *> *rows=[NSMutableArray array];for(NSString *name in managed)[rows addObject:@{@"name":name,@"kind":@"MANAGED",@"profile":TSSHProfileForName(name)}];for(NSString *name in configured)if(![managed containsObject:name])[rows addObject:@{@"name":name,@"kind":@"OPENSSH"}];selected=rows.count?MIN(selected,rows.count-1):0;fputs("\033[2J\033[H\033[38;2;122;162;247m  TERMATICA / SSH MANAGER\033[0m\n\033[38;2;107;114;128m  profiles are password-free and stored with mode 0600\033[0m\n\n",stdout);NSUInteger visible=TConfigMenuVisibleRows(9),start=selected>=visible?selected-visible+1:0;if(rows.count>visible)start=MIN(start,rows.count-visible),visible=MIN(visible,rows.count-start);for(NSUInteger index=start;index<MIN(rows.count,start+visible);index++){NSDictionary *row=rows[index],*profile=row[@"profile"];NSString *target=profile?TSSHProfileTarget(profile):row[@"name"],*detail=profile?[NSString stringWithFormat:@"%@:%@",target,profile[@"port"]]:@"uses ~/.ssh/config";fputs(index==selected?"\033[48;2;43;52;69m\033[38;2;238;241;245m":"\033[38;2;216;222;233m",stdout);fprintf(stdout," %c  %-8s  %-22.22s  %-42.42s\033[0m\n",index==selected?'>':' ',[row[@"kind"] UTF8String],[row[@"name"] UTF8String],detail.UTF8String);}if(!rows.count)fputs("  No profiles yet. Press N to add one, or configure ~/.ssh/config.\n",stdout);fputs("\n\033[38;2;107;114;128m  ENTER connect   N new   E edit   D delete   C config   I identities   Q quit\033[0m",stdout);if(message.length)fprintf(stdout,"\n\033[38;2;152;195;121m  %s\033[0m",message.UTF8String);fflush(stdout);unsigned char key=0;NSInteger direction=0;if(!TReadMenuKey(&key,&direction))continue;if(key=='q'||key=='Q')break;if(key=='j'||key=='J')selected=rows.count?(selected+1)%rows.count:0;else if(key=='k'||key=='K')selected=rows.count?(selected+rows.count-1)%rows.count:0;else if(key=='n'||key=='N')message=TSSHPromptProfile(original,raw,nil,nil);else if((key=='e'||key=='E')&&rows.count){NSDictionary *row=rows[selected],*profile=row[@"profile"];message=profile?TSSHPromptProfile(original,raw,row[@"name"],profile):@"[ OPENSSH ] edit this alias in ~/.ssh/config";}else if((key=='d'||key=='D')&&rows.count){NSDictionary *row=rows[selected];if(!row[@"profile"])message=@"[ OPENSSH ] delete this alias from ~/.ssh/config";else{NSString *answer=TConfigPrompt(original,raw,[NSString stringWithFormat:@"delete %@? [y/N]: ",row[@"name"]]);if([answer.lowercaseString isEqual:@"y"]){NSMutableDictionary *store=TSSHReadStore();[store[@"profiles"] removeObjectForKey:row[@"name"]];NSError *error=nil;message=TSSHWriteStore(store,&error)?@"[ DELETED ]":error.localizedDescription;}}}else if(key=='c'||key=='C'){tcsetattr(STDIN_FILENO,TCSAFLUSH,&original);TOpenPath([NSHomeDirectory() stringByAppendingPathComponent:@".ssh/config"]);tcsetattr(STDIN_FILENO,TCSAFLUSH,&raw);message=@"opened ~/.ssh/config";}else if(key=='i'||key=='I'){message=@"run 't ssh keys' for identity paths and fingerprints";}else if((key=='\r'||key=='\n')&&rows.count){NSDictionary *row=rows[selected],*profile=row[@"profile"]?:@{@"host":row[@"name"]};fputs("\033[?1049l\033[?25h\033[0m",stdout);tcsetattr(STDIN_FILENO,TCSAFLUSH,&original);signal(SIGINT,previous);return TSSHExecProfile(profile,@[]);}}fputs("\033[?1049l\033[?25h\033[0m\n",stdout);tcsetattr(STDIN_FILENO,TCSAFLUSH,&original);signal(SIGINT,previous);return TMenuInterrupted?130:0;}
static int TRunSSHCLI(int argc,const char *argv[]){if(argc<3)return TRunSSHManager();NSString *action=[[NSString stringWithUTF8String:argv[2]] lowercaseString];if([action isEqual:@"help"]){fputs("usage: termatica ssh [list|add|set|show|rename|remove|connect|command|check|split|tile|config|known-hosts|keys|keygen]\n",stdout);return 0;}if([action isEqual:@"list"]){BOOL json=argc==4&&!strcmp(argv[3],"--json");NSDictionary *profiles=TSSHReadStore()[@"profiles"];if(json){NSData *data=[NSJSONSerialization dataWithJSONObject:profiles options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:nil];fwrite(data.bytes,1,data.length,stdout);fputc('\n',stdout);}else for(NSString *name in TSSHManagedNames()){NSDictionary *profile=profiles[name];fprintf(stdout,"%-20s  %-36s  port %ld%s\n",name.UTF8String,TSSHProfileTarget(profile).UTF8String,(long)[profile[@"port"] integerValue],[profile[@"proxyJump"] length]?[[NSString stringWithFormat:@"  via %@",profile[@"proxyJump"]] UTF8String]:"");}return 0;}if([action isEqual:@"add"]||[action isEqual:@"set"]){if(argc<5){fputs("usage: termatica ssh add NAME HOST [--user USER] [--port PORT] [--identity PATH] [--jump HOST] [-L SPEC] [-R SPEC] [-D SPEC] [-o KEY=VALUE]\n",stderr);return 2;}NSString *failure=nil,*name=[NSString stringWithUTF8String:argv[3]];NSDictionary *profile=TSSHProfileFromArguments(argc,argv,4,&failure);if(profile&&!failure)failure=TSSHSaveProfile(name,profile,[action isEqual:@"set"]);if(failure){fprintf(stderr,"termatica ssh: %s\n",failure.UTF8String);return 2;}fprintf(stdout,"saved SSH profile %s in %s\n",name.UTF8String,TSSHProfilesPath().fileSystemRepresentation);return 0;}if([action isEqual:@"show"]&&argc==4){NSDictionary *profile=TSSHProfileForName([NSString stringWithUTF8String:argv[3]]);if(!profile)return 1;NSData *data=[NSJSONSerialization dataWithJSONObject:profile options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:nil];fwrite(data.bytes,1,data.length,stdout);fputc('\n',stdout);return 0;}if([action isEqual:@"rename"]&&argc==5){NSString *old=[NSString stringWithUTF8String:argv[3]],*next=[NSString stringWithUTF8String:argv[4]];if(!TSafeIdentifier(next)){fputs("termatica ssh: invalid new profile name\n",stderr);return 2;}NSMutableDictionary *store=TSSHReadStore(),*profiles=store[@"profiles"];if(!profiles[old]||profiles[next])return 1;profiles[next]=profiles[old];[profiles removeObjectForKey:old];return TSSHWriteStore(store,nil)?0:1;}if(([action isEqual:@"remove"]||[action isEqual:@"delete"])&&argc==4){NSString *name=[NSString stringWithUTF8String:argv[3]];NSMutableDictionary *store=TSSHReadStore(),*profiles=store[@"profiles"];if(!profiles[name])return 1;[profiles removeObjectForKey:name];return TSSHWriteStore(store,nil)?0:1;}if([@[@"config",@"known-hosts"] containsObject:action]){NSString *path=[NSHomeDirectory() stringByAppendingPathComponent:[action isEqual:@"config"]?@".ssh/config":@".ssh/known_hosts"];TOpenPath(path);fprintf(stdout,"opened %s\n",path.fileSystemRepresentation);return 0;}if([action isEqual:@"keys"]){NSString *root=[NSHomeDirectory() stringByAppendingPathComponent:@".ssh"];for(NSString *name in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:root error:nil]?:@[] sortedArrayUsingSelector:@selector(compare:)])if([name hasPrefix:@"id_"]&&![name hasSuffix:@".pub"]){NSString *private=[root stringByAppendingPathComponent:name],*public=[private stringByAppendingString:@".pub"];int status=0;NSData *data=[NSFileManager.defaultManager fileExistsAtPath:public]?TRunTaskOutput(@"/usr/bin/ssh-keygen",@[@"-lf",public],nil,&status,nil):nil;NSString *fingerprint=data?[[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding]:@"private key (no .pub file)\n";fprintf(stdout,"%s\n  %s",private.fileSystemRepresentation,fingerprint.UTF8String);}return 0;}if([action isEqual:@"keygen"]&&argc>=4){NSString *name=[NSString stringWithUTF8String:argv[3]],*type=argc>=5?[NSString stringWithUTF8String:argv[4]]:@"ed25519";if(!TSafeIdentifier(name)||![@[@"ed25519",@"ecdsa",@"rsa"] containsObject:type]){fputs("usage: termatica ssh keygen NAME [ed25519|ecdsa|rsa]\n",stderr);return 2;}NSString *sshRoot=[NSHomeDirectory() stringByAppendingPathComponent:@".ssh"];[NSFileManager.defaultManager createDirectoryAtPath:sshRoot withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:nil];NSString *path=[sshRoot stringByAppendingPathComponent:[@"id_" stringByAppendingString:name]];execl("/usr/bin/ssh-keygen","ssh-keygen","-t",type.UTF8String,"-f",path.fileSystemRepresentation,NULL);return 127;}if([@[@"connect",@"command",@"check",@"split"] containsObject:action]){if(argc<4)return 2;NSString *name=[NSString stringWithUTF8String:argv[3]];NSDictionary *profile=TSSHProfileForName(name)?:@{@"host":name};int extraStart=4;if(extraStart<argc&&!strcmp(argv[extraStart],"--"))extraStart++;NSMutableArray *extra=[NSMutableArray array];for(int index=extraStart;index<argc;index++)[extra addObject:[NSString stringWithUTF8String:argv[index]]];if([action isEqual:@"command"]){fputs([[TSSHShellCommand(profile,extra) stringByAppendingString:@"\n"] UTF8String],stdout);return 0;}if([action isEqual:@"check"]){NSMutableArray *args=[@[@"-o",@"BatchMode=yes",@"-o",@"ConnectTimeout=5"] mutableCopy];[args addObjectsFromArray:TSSHArguments(profile,@[@"exit"] )];int status=0;TRunTaskOutput(@"/usr/bin/ssh",args,nil,&status,nil);return status;}if([action isEqual:@"split"]){BOOL vertical=extra.count&&[[(NSString *)extra.firstObject lowercaseString] isEqual:@"vertical"];TPostCLICommand(vertical?@"splitVertical":@"splitHorizontal");usleep(80000);BOOL sent=TPostCLIRequest(@{@"command":@"sendText",@"text":[TSSHShellCommand(profile,@[]) stringByAppendingString:@"\n"]});return sent?0:1;}return TSSHExecProfile(profile,extra);}if([action isEqual:@"tile"]){if(argc<4)return 2;BOOL vertical=argc>4&&!strcmp(argv[3],"--vertical");int start=vertical?4:3;for(int index=start;index<argc;index++){NSString *name=[NSString stringWithUTF8String:argv[index]];NSDictionary *profile=TSSHProfileForName(name)?:@{@"host":name};if(index>start){TPostCLICommand(vertical?@"splitVertical":@"splitHorizontal");usleep(80000);}if(!TPostCLIRequest(@{@"command":@"sendText",@"text":[TSSHShellCommand(profile,@[]) stringByAppendingString:@"\n"]}))return 1;usleep(80000);}return 0;}fputs("termatica ssh: unknown action; run 'termatica ssh help'\n",stderr);return 2;}

static void TPrintJSON(id value){NSData *data=[NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:nil];if(data){fwrite(data.bytes,1,data.length,stdout);fputc('\n',stdout);}}
static int TAutomationRequest(NSDictionary *request,BOOL print){NSDictionary *reply=TRequestCLI(request,5);if(!reply){fputs("termatica automation: the Termatica app is not running or did not reply\n",stderr);return 1;}if(print)TPrintJSON(reply);else if(![reply[@"ok"] boolValue])fprintf(stderr,"termatica automation: %s\n",[reply[@"error"]?:@"request failed" UTF8String]);return [reply[@"ok"] boolValue]?0:1;}
static int TRunLaunchRecipeCLI(int argc,const char *argv[]){if(argc<4){fputs("usage: termatica automation recipe [list|show|save|run|remove] ...\n",stderr);return 2;}NSString *action=[[NSString stringWithUTF8String:argv[3]] lowercaseString];NSMutableDictionary *store=TLaunchRecipeStore(),*recipes=store[@"recipes"];if([action isEqual:@"list"]){for(NSString *name in [recipes.allKeys sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]){NSDictionary *recipe=recipes[name];fprintf(stdout,"%-20s  %s  %lu SSH profile(s)\n",name.UTF8String,[recipe[@"direction"] UTF8String],(unsigned long)[recipe[@"profiles"] count]);}return 0;}if([action isEqual:@"show"]&&argc==5){NSDictionary *recipe=recipes[[NSString stringWithUTF8String:argv[4]]];if(!recipe)return 1;TPrintJSON(recipe);return 0;}if([action isEqual:@"save"]&&argc>=6){NSString *name=[NSString stringWithUTF8String:argv[4]],*direction=@"horizontal";int start=5;if(!strcmp(argv[start],"--vertical")){direction=@"vertical";start++;}else if(!strcmp(argv[start],"--horizontal"))start++;if(!TSafeIdentifier(name)||start>=argc||argc-start>9){fputs("termatica automation recipe: use a safe name and 1 to 9 SSH profiles\n",stderr);return 2;}NSMutableArray *profiles=[NSMutableArray array];for(int i=start;i<argc;i++){NSString *profile=[NSString stringWithUTF8String:argv[i]];if(!TSSHProfileForName(profile)){fprintf(stderr,"termatica automation recipe: unknown SSH profile %s\n",profile.UTF8String);return 2;}[profiles addObject:profile];}recipes[name]=@{@"kind":@"ssh-layout",@"direction":direction,@"profiles":profiles};NSError *error=nil;if(!TWriteLaunchRecipeStore(store,&error)){fprintf(stderr,"termatica automation recipe: %s\n",error.localizedDescription.UTF8String);return 1;}fprintf(stdout,"saved launch recipe %s in %s\n",name.UTF8String,TLaunchRecipesPath().fileSystemRepresentation);return 0;}if(([@"remove" isEqual:action]||[@"delete" isEqual:action])&&argc==5){NSString *name=[NSString stringWithUTF8String:argv[4]];if(!recipes[name])return 1;[recipes removeObjectForKey:name];return TWriteLaunchRecipeStore(store,nil)?0:1;}if([action isEqual:@"run"]&&argc==5){NSString *name=[NSString stringWithUTF8String:argv[4]],*failure=nil;NSDictionary *recipe=recipes[name];NSArray *commands=recipe?TLaunchRecipeCommands(recipe,&failure):nil;if(!commands){fprintf(stderr,"termatica automation recipe: %s\n",(failure?:@"recipe not found").UTF8String);return 1;}return TAutomationRequest(@{@"command":@"automation",@"action":@"recipe",@"name":name,@"direction":recipe[@"direction"]?:@"horizontal",@"commands":commands},NO);}fputs("termatica automation recipe: invalid action or arguments\n",stderr);return 2;}
static int TRunAutomationCLI(int argc,const char *argv[]){if(argc<3){fputs("usage: termatica automation [status|new-tab|new-window|close|split|focus|send|run|key|activate|recipe]\n",stderr);return 2;}NSString *action=[[NSString stringWithUTF8String:argv[2]] lowercaseString];if([action isEqual:@"recipe"])return TRunLaunchRecipeCLI(argc,argv);NSMutableDictionary *request=[@{@"command":@"automation",@"action":action} mutableCopy];BOOL print=[action isEqual:@"status"];if([@[@"new-tab",@"new-window"] containsObject:action]){for(int i=3;i<argc;i++){NSString *flag=[NSString stringWithUTF8String:argv[i]];if(i+1>=argc||![@[@"--cwd",@"--command"] containsObject:flag])return 2;request[[flag isEqual:@"--cwd"]?@"cwd":@"text"]=[NSString stringWithUTF8String:argv[++i]];}}else if([action isEqual:@"close"]){if(argc!=4)return 2;request[@"target"]=[[NSString stringWithUTF8String:argv[3]] lowercaseString];}else if([action isEqual:@"split"]){request[@"direction"]=argc>=4?[[NSString stringWithUTF8String:argv[3]] lowercaseString]:@"horizontal";for(int i=4;i<argc;i++){NSString *flag=[NSString stringWithUTF8String:argv[i]];if(i+1>=argc||![@[@"--cwd",@"--command"] containsObject:flag])return 2;request[[flag isEqual:@"--cwd"]?@"cwd":@"text"]=[NSString stringWithUTF8String:argv[++i]];}}else if([action isEqual:@"focus"]){if(argc<4)return 2;request[@"target"]=[[NSString stringWithUTF8String:argv[3]] lowercaseString];if(argc>=5)request[@"index"]=@([[NSString stringWithUTF8String:argv[4]] integerValue]);}else if([action isEqual:@"send"]||[action isEqual:@"run"]){if(argc<4)return 2;NSMutableArray *parts=[NSMutableArray array];for(int i=3;i<argc;i++)[parts addObject:[NSString stringWithUTF8String:argv[i]]];request[@"text"]=[parts componentsJoinedByString:@" "];}else if([action isEqual:@"key"]){if(argc!=4)return 2;request[@"key"]=[[NSString stringWithUTF8String:argv[3]] lowercaseString];}else if(![@[@"status",@"activate"] containsObject:action]){fputs("termatica automation: unknown action\n",stderr);return 2;}return TAutomationRequest(request,print);}

static int TRunLocalBenchmark(TConfig *config,NSString *mode);
static int TRunComparison(TConfig *config,NSString *mode,const char *format) {
    NSString *script=[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Benchmarks/benchmark-live-matrix.sh"];
    NSString *app=[NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/MacOS/Termatica"];
    [config ensureEditableFile];
    // Replace the CLI so Ctrl-C reaches the runner and its cleanup trap.
    execl("/bin/zsh","zsh",script.fileSystemRepresentation,mode.UTF8String,config.fontName.UTF8String,
          [NSString stringWithFormat:@"%.1f",config.fontSize].UTF8String,app.fileSystemRepresentation,
          config.path.fileSystemRepresentation,format,(char *)NULL);
    perror("termatica bench");
    return 1;
}

static int TRunCLI(int argc, const char *argv[]) {
    NSString *arg=argc>1?[NSString stringWithUTF8String:argv[1]]:@"help";
    NSDictionary *quick=@{@"sm":@"system-monitor",@"a":@"automation",@"b":@"benchmark",@"c":@"config",@"cf":@"config-file",@"u":@"update",@"r":@"reload",@"e":@"editor",@"x":@"run",@"h":@"help",@"v":@"version"};
    arg=quick[arg]?:arg;
    if([arg isEqual:@"help"]){
        fprintf(stdout,"Termatica %s\n\nCOMMANDS\n\nREMOTE & SYSTEM\n  ssh [action]       Manage, check, connect, split, and tile SSH profiles\n  automation ...     Control tabs, splits, focus, commands, input, and recipes\n  system-monitor     Show live system and process statistics\n\nCONFIGURATION\n  config [action]    Open settings or manage named configurations\n  config-file [path] Open or print the selected JSON configuration\n  reload             Reload saved configuration in the running app\n\nTOOLS\n  benchmark [all]    Run inline tests (bench or t b) or compare terminals\n  editor <name> ...  Run Vim, Neovim, Emacs, Nano, Micro, or Helix\n  run <name> [text]  Run an enabled extension command\n  completions ...    Generate or install shell completions\n\nMAINTENANCE\n  update [check]     Install or check for the latest verified release\n  help               Show this command list\n  version            Print the app version\n",TCurrentVersion().UTF8String);return 0;
    }
    if([arg isEqual:@"version"]){fprintf(stdout,"Termatica %s\n",TCurrentVersion().UTF8String);return 0;}
    if([arg isEqual:@"benchmark"]||[arg isEqual:@"bench"]){
        NSString *mode=argc>2?[@(argv[2]) lowercaseString]:@"local";
        if(argc<=3&&[@[@"local",@"ai",@"streaming",@"multitasking",@"stress"] containsObject:mode])
            return TRunLocalBenchmark([TConfig new],mode);
        if([mode isEqual:@"a"])mode=@"all";
        if([mode isEqual:@"saved"])mode=@"termatica";
        if((argc==3&&[@[@"all",@"termatica",@"full",@"history",@"compare",@"export"] containsObject:mode])||
           (argc==4&&[mode isEqual:@"export"]))
            return TRunComparison([TConfig new],mode,argc==4?argv[3]:NULL);
        BOOL help=argc==3&&(!strcmp(argv[2],"--help")||!strcmp(argv[2],"help"));
        fputs("Usage: termatica bench [mode]\n"
              "  t b                       Local throughput and paint timings\n"
              "  t b ai                    Synthetic coding assistant output\n"
              "  t b streaming             Small streaming writes\n"
              "  t b multitasking          Four interleaved terminal models\n"
              "  t b stress                Sustained four-model load\n"
              "  t b all                   Compare installed terminals using Kitty\n"
              "  t b saved                 Compare with cached peers\n"
              "  t b full                  Five fresh comparisons with rotated order\n"
              "  t b history               Last 20 complete comparisons\n"
              "  t b compare               Changes since the previous comparison\n"
              "  t b export [json|csv|md]  Latest complete matrix\n",help?stdout:stderr);
        return help?0:2;
    }
    if([arg isEqual:@"ssh"])return TRunSSHCLI(argc,argv);
    if([arg isEqual:@"automation"])return TRunAutomationCLI(argc,argv);
    if([arg isEqual:@"system-monitor"]||[arg isEqual:@"monitor"])return TRunSystemMonitorCLI(argc,argv);
    if([arg isEqual:@"editor"]||[arg isEqual:@"--editor"]||[arg isEqual:@"edit"]||[arg isEqual:@"--edit"])return TRunEditorCLI(argc,argv);
    if([arg isEqual:@"completions"]||[arg isEqual:@"--completions"])return TRunCompletionsCLI(argc,argv);
    if([arg isEqual:@"run"]||[arg isEqual:@"--run"]){if(argc<3){fputs("termatica: run requires an extension command name\n",stderr);return 2;}NSMutableArray *parts=[NSMutableArray array];for(int i=3;i<argc;i++)if(argv[i])[parts addObject:[NSString stringWithUTF8String:argv[i]]];BOOL sent=TPostCLIRequest(@{@"command":@"run",@"name":[NSString stringWithUTF8String:argv[2]],@"query":[parts componentsJoinedByString:@" "]});if(!sent){fputs("termatica: the Termatica app is not running\n",stderr);return 1;}return 0;}
    TConfig *config=[TConfig new];
    if([arg isEqual:@"config"])return TRunUnifiedConfigCLI(argc,argv,config);
    if([arg isEqual:@"config-file"]){[config ensureEditableFile];if(argc>=3&&!strcmp(argv[2],"path"))fprintf(stdout,"%s\n",config.path.fileSystemRepresentation);else{TOpenPath(config.path);fprintf(stdout,"opened %s\n",config.path.fileSystemRepresentation);}return 0;}
    if([arg isEqual:@"update"])return TRunUpdateCLI(argc,argv,config);
    if([arg isEqual:@"--reload"]||[arg isEqual:@"reload"]){TPostCLICommand(@"reload");fputs("reload requested\n",stdout);return 0;}
    fprintf(stderr,"termatica: unknown command: %s\nRun 'termatica help'.\n",arg.UTF8String);return 2;
}

enum { TBold = 1, TItalic = 2, TUnderline = 4, TInverse = 8, TWide = 16, TContinuation = 32, TCluster = 64 };
enum { TStyleMask = TBold|TItalic|TUnderline|TInverse };
enum { TClusterBase = 0x110000 };

@interface TAppKitRenderBackend : NSObject <TRenderBackend>
@property(nonatomic,copy) void (^presentHandler)(TRenderSnapshot *snapshot);
@property(nonatomic,readwrite) uint64_t lastPresentedGeneration;
- (instancetype)initWithPresentHandler:(void (^)(TRenderSnapshot *snapshot))handler;
@end

@implementation TAppKitRenderBackend {
    BOOL _stopped;
}
- (instancetype)initWithPresentHandler:(void (^)(TRenderSnapshot *))handler {if((self=[super init]))_presentHandler=[handler copy];return self;}
- (NSString *)name {return @"appkit";}
- (BOOL)configureWithMetrics:(TRenderMetrics)metrics error:(NSError **)error {return metrics.rows&&metrics.columns&&metrics.viewportWidth>0&&metrics.viewportHeight>0;}
- (void)presentSnapshot:(TRenderSnapshot *)snapshot {if(_stopped||!snapshot.isValid||snapshot.generation<self.lastPresentedGeneration)return;self.lastPresentedGeneration=snapshot.generation;if(_presentHandler)_presentHandler(snapshot);}
- (void)invalidateCaches {}
- (void)shutdown {_stopped=YES;_presentHandler=nil;}
@end

static NSRect TCursorRect(TRenderSnapshot *snapshot) {
    if(!snapshot.isValid||!snapshot.cursorVisible)return NSZeroRect;
    NSDictionary *style=snapshot.style;NSString *cursorStyle=style[@"cursorStyle"]?:@"block";CGFloat cellWidth=snapshot.metrics.cellWidth,cellHeight=snapshot.metrics.cellHeight,left=[style[@"left"] doubleValue],top=[style[@"top"] doubleValue],width=cellWidth,height=cellHeight,x=left+snapshot.cursorX*cellWidth,y=top+snapshot.cursorY*cellHeight,thickness=MAX(1,[style[@"cursorThickness"] doubleValue]);if([cursorStyle isEqual:@"bar"])width=MIN(cellWidth,thickness);else if([cursorStyle isEqual:@"underline"]){height=MIN(cellHeight,thickness);y+=cellHeight-height;}return NSMakeRect(x,y,MAX(1,width),MAX(1,height));
}

@interface TIntelCursorOverlayView : NSView
@end
@implementation TIntelCursorOverlayView
- (NSView *)hitTest:(NSPoint)point {return nil;}
@end

static BOOL TUseIntelCursorOverlay(void) {
#if defined(__x86_64__)
    return YES;
#else
    const char *forced=getenv("TERMATICA_FORCE_INTEL_CURSOR_OVERLAY");return forced&&*forced&&strcmp(forced,"0")!=0;
#endif
}

static NSInteger TAccumulatePreciseScroll(CGFloat raw,CGFloat cellHeight,BOOL began,CGFloat *accumulator) {
    if(!accumulator||fabs(raw)<0.001)return 0;
    if(began||(*accumulator!=0&&((*accumulator>0)!=(raw>0))))*accumulator=0;
    *accumulator+=raw/MAX(2.0,cellHeight*0.22);
    NSInteger lines=(NSInteger)trunc(*accumulator);*accumulator-=lines;return lines;
}

@interface TTerminalView : NSView <NSTextInputClient>
@property TConfig *config;
@property CGFloat leadingOverlayInset;
@property CGFloat topContentInset;
@property (copy) void (^titleChanged)(NSString *title);
@property (copy) void (^cwdChanged)(NSString *cwd);
@property (copy) void (^focused)(void);
@property (copy) void (^tileDragBegan)(TTerminalView *terminal, NSEvent *event);
@property (copy) void (^tileDragMoved)(TTerminalView *terminal, NSEvent *event);
@property (copy) void (^tileDragEnded)(TTerminalView *terminal, NSEvent *event);
@property(nonatomic) BOOL activeTerminal;
@property BOOL verticalSplit;
@property BOOL splitBefore;
@property(weak) TTerminalView *splitAnchor;
@property(nonatomic) BOOL tiledRendering;
@property NSString *launchDirectory;
@property (copy) void (^splitShortcut)(void);
@property (copy) void (^verticalSplitShortcut)(void);
@property (copy) void (^nextSplitShortcut)(void);
@property (copy) void (^prevSplitShortcut)(void);
- (instancetype)initWithFrame:(NSRect)frame config:(TConfig *)config;
- (instancetype)initWithFrame:(NSRect)frame config:(TConfig *)config deferPresentation:(BOOL)deferPresentation;
- (void)startCursorBlink;
- (void)configureBlinkForVisibleWindow:(BOOL)visible;
#if TERMATICA_BENCHMARKS
- (TRenderSnapshot *)consumeTestFrame:(BOOL)forceFull;
#endif
- (void)preparePresentation;
- (BOOL)startShell;
- (void)stopShellTerminating:(BOOL)terminate;
- (void)drainPendingData;
- (void)consumeData:(NSData *)data;
- (void)consumeBytes:(const uint8_t *)bytes length:(NSUInteger)length;
- (void)putASCIIBytes:(const uint8_t *)bytes length:(NSUInteger)length __attribute__((objc_direct));
- (void)putCodepoint:(uint32_t)codepoint __attribute__((objc_direct));
- (void)putCodepoints:(const uint32_t *)codepoints count:(NSUInteger)count __attribute__((objc_direct));
- (void)handleControl:(uint8_t)control __attribute__((objc_direct));
- (void)handleEscape:(uint8_t)finalByte __attribute__((objc_direct));
- (void)executeCSI:(uint8_t)command prefix:(uint8_t)prefix intermediate:(uint8_t)intermediate parameters:(const int *)parameters count:(NSUInteger)count __attribute__((objc_direct));
- (void)finishOSC:(NSString *)osc __attribute__((objc_direct));
- (void)sendString:(NSString *)string;
- (BOOL)captureKeybindingEvent:(NSEvent *)event;
- (BOOL)hasPendingKeybindingCapture;
- (void)scrollByLines:(NSInteger)lines;
- (void)jumpToPromptDirection:(NSInteger)direction;
- (void)routeWheelLines:(NSInteger)lines event:(NSEvent *)event modifierFlags:(NSEventModifierFlags)modifiers;
- (BOOL)insertDroppedFileURLs:(NSArray<NSURL *> *)files;
- (NSString *)functionalKeySequenceForKeyCode:(unsigned short)key modifier:(NSInteger)modifier;
- (NSString *)kittyTextCodepoints:(NSString *)text;
- (BOOL)shouldForwardApplicationMouseWithModifiers:(NSEventModifierFlags)modifiers;
- (NSString *)selectedText;
- (const TCell *)lineAtDocumentIndex:(NSInteger)index temporary:(NSData **)temporary;
- (NSInteger)documentRowForVisibleRow:(NSInteger)row;
- (void)discardSelectionDocumentRows:(NSUInteger)rows;
- (void)startDiagnosticInputCapture;
- (NSData *)finishDiagnosticInputCapture;
- (void)reloadAppearance;
- (void)recoverPresentationAfterLifecycleChange;
- (void)recoverPresentationAfterLifecycleChange:(NSString *)reason;
- (void)clearTerminal;
- (void)clearScrollbackPreservingPrompt;
- (void)releaseAnimationLayer;
- (BOOL)usesMetalRenderer;
- (NSString *)visibleText;
- (void)setHiddenPathEnabled:(BOOL)enabled;
- (NSString *)workingDirectory;
- (NSDictionary *)diagnosticState;
- (NSDictionary *)retryMetalRenderer;
- (TRenderSnapshot *)renderSnapshot;
#if TERMATICA_BENCHMARKS
- (void)setDisplaySnapshotForRendererSelfTest:(TRenderSnapshot *)snapshot;
- (BOOL)configureRendererForSnapshotSelfTest:(TRenderSnapshot *)snapshot;
- (void)presentSnapshotForRendererSelfTest:(TRenderSnapshot *)snapshot;
- (NSDictionary *)metalFrameCaptureForRendererSelfTest;
- (NSDictionary *)metalCacheDiagnosticsForRendererSelfTest;
- (NSDictionary *)metalSchedulerDiagnosticsForRendererSelfTest;
- (void)purgeMetalCachesForRendererSelfTest;
#endif
- (void)configureRenderBackend;
- (void)presentTerminalSnapshot:(TRenderSnapshot *)snapshot;
- (void)updateIntelCursorOverlayForSnapshot:(TRenderSnapshot *)snapshot;
- (void)fallbackToAppKitForError:(NSError *)error;
- (uint64_t)presentFrameForBenchmark;
- (uint64_t)presentFrameForBenchmarkWithScrollDelta:(NSInteger)delta;
- (void)renderImage:(CGImageRef)image atRow:(NSUInteger)row col:(NSUInteger)col width:(NSUInteger)w height:(NSUInteger)h scale:(BOOL)scale;
- (void)deleteImageWithID:(NSString *)imageID;
- (void)queryImageWithID:(NSString *)imageID;
- (void)parseSixel:(NSString *)data;
- (void)consumeKittyGraphicBytes:(const uint8_t *)bytes length:(NSUInteger)length;
- (void)parseIterm2Image:(NSString *)osc;
- (void)searchScrollback;
- (void)closeSearch;
- (void)executeSearch:(id)sender;
- (void)navigateSearch:(NSInteger)direction;
- (void)toggleSearchCase:(id)sender;
- (BOOL)cellInSearchResult:(NSUInteger)x y:(NSUInteger)y;
@end

static BOOL TKittyByteParameter(const uint8_t *bytes,NSUInteger headerEnd,uint8_t key,const uint8_t **value,NSUInteger *valueLength){
    for(NSUInteger start=1;start<headerEnd;){NSUInteger end=start;while(end<headerEnd&&bytes[end]!=',')end++;if(end>start+2&&bytes[start]==key&&bytes[start+1]=='='){if(value)*value=bytes+start+2;if(valueLength)*valueLength=end-start-2;return YES;}start=end+1;}return NO;
}
static NSUInteger TKittyByteInteger(const uint8_t *bytes,NSUInteger headerEnd,uint8_t key){
    const uint8_t *value=NULL;NSUInteger length=0,result=0;if(!TKittyByteParameter(bytes,headerEnd,key,&value,&length))return 0;for(NSUInteger i=0;i<length&&value[i]>='0'&&value[i]<='9';i++)result=result*10+value[i]-'0';return result;
}
static void TKittyByteControls(const uint8_t *bytes,NSUInteger headerEnd,uint8_t *action,BOOL *more){
    for(NSUInteger start=1;start<headerEnd;){NSUInteger end=start;while(end<headerEnd&&bytes[end]!=',')end++;if(end>start+2&&bytes[start+1]=='='){if(bytes[start]=='a')*action=bytes[start+2];else if(bytes[start]=='m')*more=bytes[start+2]=='1';}start=end+1;}
}
static BOOL TKittyBase64IsZero(const uint8_t *bytes,NSUInteger length){
    const uint64_t allA=UINT64_C(0x4141414141414141);while(length>=32){uint64_t a,b,c,d;memcpy(&a,bytes,8);memcpy(&b,bytes+8,8);memcpy(&c,bytes+16,8);memcpy(&d,bytes+24,8);if((a^allA)|(b^allA)|(c^allA)|(d^allA))break;bytes+=32;length-=32;}while(length>=8){uint64_t word;memcpy(&word,bytes,8);if(word!=allA)break;bytes+=8;length-=8;}while(length){uint8_t byte=*bytes++;if(byte!='A')return byte=='='&&(length==1||(length==2&&*bytes=='='));length--;}return YES;
}
typedef struct {void *terminal;BOOL visible;} TDecodeContext;
static inline TTerminalView *TDecodeTerminal(void *context){return (__bridge TTerminalView *)((TDecodeContext *)context)->terminal;}
static void TTerminalASCII(void *context,const uint8_t *bytes,size_t length){((TDecodeContext *)context)->visible=YES;[TDecodeTerminal(context) putASCIIBytes:bytes length:length];}
static void TTerminalCodepoint(void *context,uint32_t codepoint){((TDecodeContext *)context)->visible=YES;[TDecodeTerminal(context) putCodepoint:codepoint];}
static void TTerminalCodepoints(void *context,const uint32_t *codepoints,size_t count){((TDecodeContext *)context)->visible=YES;[TDecodeTerminal(context) putCodepoints:codepoints count:count];}
static void TTerminalControl(void *context,uint8_t control){((TDecodeContext *)context)->visible=YES;[TDecodeTerminal(context) handleControl:control];}
static void TTerminalEscape(void *context,uint8_t finalByte){((TDecodeContext *)context)->visible=YES;[TDecodeTerminal(context) handleEscape:finalByte];}
static void TTerminalCSI(void *context,uint8_t finalByte,uint8_t prefix,uint8_t intermediate,const int *parameters,size_t count){if(finalByte!='n'&&finalByte!='c'&&finalByte!='m')((TDecodeContext *)context)->visible=YES;[TDecodeTerminal(context) executeCSI:finalByte prefix:prefix intermediate:intermediate parameters:parameters count:count];}
static void TTerminalString(void *context,const uint8_t *bytes,size_t length){
    if(!length)return;
    uint8_t first=bytes[0];
    if(first=='G'){[TDecodeTerminal(context) consumeKittyGraphicBytes:bytes length:length];return;}
    BOOL recognized=first=='G'||first=='q'||first=='0'||first=='2'||first=='4'||first=='7'||first=='8'||first=='9'||first=='1'||first=='5'||(length>=3&&bytes[0]=='b'&&bytes[1]=='s'&&bytes[2]=='u')||(length>=3&&bytes[0]=='e'&&bytes[1]=='s'&&bytes[2]=='u');
    if(!recognized)return;
    ((TDecodeContext *)context)->visible=YES;
    NSString *value=[[NSString alloc]initWithBytes:bytes length:length encoding:NSISOLatin1StringEncoding]?:@"";
    [TDecodeTerminal(context) finishOSC:value];
}

static NSString *TShortcutForEvent(NSEvent *event) {
    if(!event||event.type!=NSEventTypeKeyDown)return nil;NSDictionary<NSNumber *,NSString *> *special=@{@36:@"return",@76:@"return",@48:@"tab",@51:@"delete",@53:@"escape",@123:@"left",@124:@"right",@125:@"down",@126:@"up",@115:@"home",@119:@"end",@116:@"page-up",@121:@"page-down",@117:@"forward-delete",@122:@"f1",@120:@"f2",@99:@"f3",@118:@"f4",@96:@"f5",@97:@"f6",@98:@"f7",@100:@"f8",@101:@"f9",@109:@"f10",@103:@"f11",@111:@"f12"};NSString *key=special[@(event.keyCode)];if(!key.length){key=event.charactersIgnoringModifiers.lowercaseString;if(!key.length)return nil;unichar value=[key characterAtIndex:0];if(value==' ')key=@"space";else if(value=='+')key=@"plus";else if(value<0x21||value==0x7f)return nil;else key=[key substringWithRange:[key rangeOfComposedCharacterSequenceAtIndex:0]];}NSEventModifierFlags flags=event.modifierFlags&NSEventModifierFlagDeviceIndependentFlagsMask;NSMutableArray<NSString *> *parts=[NSMutableArray array];if(flags&NSEventModifierFlagCommand)[parts addObject:@"cmd"];if(flags&NSEventModifierFlagShift)[parts addObject:@"shift"];if(flags&NSEventModifierFlagOption)[parts addObject:@"option"];if(flags&NSEventModifierFlagControl)[parts addObject:@"control"];[parts addObject:key];return [parts componentsJoinedByString:@"+"];
}
static NSString *TCanonicalShortcut(NSString *spec) {
    NSArray<NSString *> *raw=[spec.lowercaseString componentsSeparatedByString:@"+"];if(!raw.count)return @"";NSMutableSet<NSString *> *parts=[NSMutableSet setWithArray:raw];NSString *key=raw.lastObject?:@"";NSMutableArray<NSString *> *ordered=[NSMutableArray array];if([parts containsObject:@"cmd"]||[parts containsObject:@"command"])[ordered addObject:@"cmd"];if([parts containsObject:@"shift"])[ordered addObject:@"shift"];if([parts containsObject:@"option"]||[parts containsObject:@"alt"])[ordered addObject:@"option"];if([parts containsObject:@"control"]||[parts containsObject:@"ctrl"])[ordered addObject:@"control"];if([key isEqual:@" "])key=@"space";else if([key isEqual:@"+"])key=@"plus";if(key.length)[ordered addObject:key];return [ordered componentsJoinedByString:@"+"];
}
static BOOL TEventMatchesShortcut(NSEvent *event,NSString *spec) {return spec.length&&[(TShortcutForEvent(event)?:@"") isEqual:TCanonicalShortcut(spec)];}

// Prepare strings in the parent. Only async-signal-safe operations may run
// between forkpty and execve in an already multithreaded application.
static pid_t TSpawnShell(TConfig *config,NSString *launchDirectory,int *master,struct winsize ws) {
    NSMutableDictionary *environment=[NSProcessInfo.processInfo.environment mutableCopy];
    NSString *completionRoot=[TConfigDirectoryPath() stringByAppendingPathComponent:@"completions"];
    NSString *integrationRoot=[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"ShellIntegration"],*shellName=config.shell.lastPathComponent.lowercaseString;
    environment[@"TERM"]=@"xterm-256color";
    environment[@"COLORTERM"]=@"truecolor";
    if(!environment[@"CLICOLOR"])environment[@"CLICOLOR"]=@"1";
    if(!environment[@"LSCOLORS"])environment[@"LSCOLORS"]=@"Gxfxcxdxbxegedabagacad";
    environment[@"TERM_PROGRAM"]=@"Termatica";
    environment[@"TERM_PROGRAM_VERSION"]=TCurrentVersion();
    environment[@"TERMATICA_COMPLETIONS"]=completionRoot;
    if(config.shellIntegration){
        NSString *script=[integrationRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"termatica.%@",[shellName isEqual:@"zsh"]?@"zsh":([shellName isEqual:@"fish"]?@"fish":@"bash")]];environment[@"TERMATICA_SHELL_INTEGRATION"]=script;
        if([shellName isEqual:@"zsh"]){const char *original=getenv("ZDOTDIR");if(!original||!*original)original=getenv("HOME");if(original)environment[@"TERMATICA_ORIGINAL_ZDOTDIR"]=@(original);environment[@"ZDOTDIR"]=[integrationRoot stringByAppendingPathComponent:@"zsh"];}
        else if([shellName isEqual:@"fish"]){NSString *share=[integrationRoot stringByAppendingPathComponent:@"share"];const char *raw=getenv("XDG_DATA_DIRS");NSString *existing=raw&&*raw?[NSString stringWithUTF8String:raw]:@"/usr/local/share:/usr/share";environment[@"XDG_DATA_DIRS"]=[NSString stringWithFormat:@"%@:%@",share,existing];}
        else if([shellName isEqual:@"bash"]||[shellName isEqual:@"sh"]){environment[@"BASH_ENV"]=script;environment[@"ENV"]=script;}
    }
    NSString *hiddenPathScript=[[[TConfigDirectoryPath() stringByAppendingPathComponent:@"extensions"] stringByAppendingPathComponent:@"hidden-path"] stringByAppendingPathComponent:@"prompt.sh"];
    environment[@"TERM_HP"]=hiddenPathScript;
    if([config isPluginEnabled:@"hidden-path"])environment[@"TERMATICA_HIDDEN_PATH"]=@"1";

    NSString *bin=NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent;
    NSString *path=NSProcessInfo.processInfo.environment[@"PATH"]?:@"/usr/bin:/bin:/usr/sbin:/sbin";
    environment[@"PATH"]=[NSString stringWithFormat:@"%@:%@",bin,path];
    const char *shell = config.shell.fileSystemRepresentation;
    NSUInteger count = config.shellArguments.count;
    char **argv = calloc(count + 2, sizeof(char *));
    if(!argv)return -1;
    argv[0] = (char *)shell;
    for (NSUInteger i = 0; i < count; i++) argv[i + 1] = (char *)[config.shellArguments[i] UTF8String];
    argv[count + 1] = NULL;
    char **envp=calloc(environment.count+1,sizeof(char *));
    if(!envp){free(argv);return -1;}
    NSUInteger index=0;
    for(NSString *key in environment){
        envp[index++]=(char *)[NSString stringWithFormat:@"%@=%@",key,environment[key]].UTF8String;
    }
    const char *cwd=launchDirectory.length?launchDirectory.fileSystemRepresentation:NULL;
    pid_t pid=forkpty(master,NULL,NULL,&ws);
    if(pid==0){
        if(cwd)chdir(cwd);
        execve(shell,argv,envp);
        _exit(127);
    }
    free(envp);free(argv);
    if(pid<0)TLog(@"forkpty failed: %s",strerror(errno));
    return pid;
}

// Main-thread handoff. Correct the boot grid when the first view is ready.
static __weak TConfig *TLaunchingConfig;
static int TLaunchingMaster=-1;
static pid_t TLaunchingChild=-1;

// Trailing default blanks are implicit. Plain Latin-1 cells need one byte,
// other packed cells need a scalar/flags word. Sparse color runs follow
// the aligned data at a fixed offset, even when a resize truncates count.
typedef struct { uint32_t start,fg,bg; } THistoryColor;
typedef struct {
    void *storage;
    uint32_t count,capacity,fg,bg;
    uint32_t packedWidth;
    uint32_t changes:31, byteCells:1;
} THistoryRow;

static void TFreeHistory(THistoryRow *rows,NSUInteger capacity){
    for(NSUInteger i=0;i<capacity;i++)free(rows[i].storage);
    free(rows);
}

@implementation TTerminalView {
    int _master;
    pid_t _pid;
    dispatch_source_t _readSource;
    dispatch_queue_t _parseQueue;
    dispatch_queue_t _writeQueue;
    dispatch_queue_t _imageQueue;
    NSObject *_ioLock;
    TCell *_cells;
    NSUInteger *_rowOrder;
    NSUInteger _cols, _rows, _cursorX, _cursorY, _savedX, _savedY;
    NSUInteger _scrollTop, _scrollBottom;
    NSUInteger _historyStart;
    THistoryRow *_historyRows;
    TCell *_historyBlankRow;
    NSUInteger _historyBlankCols;
    BOOL _historyBlankValid;
    NSUInteger _historyCapacity;
    NSUInteger _historyCount;
    NSUInteger _historyCols;
    NSMutableData *_scratchLine;
    NSMutableData *_glyphScratch;
    NSMutableData *_colorScratch;
    NSMutableData *_diagnosticInput;
    NSMutableArray<NSData *> *_pendingChunks;
    NSUInteger _pendingBytes, _pendingHead, _nextReadSize;
    BOOL _profileIO;
    uint64_t _profileBytes,_profileReads,_profileChunks,_profileQueueHigh;
    double _profileLockSeconds,_profileDecodeSeconds;
    BOOL _drainScheduled;
    BOOL _displayScheduled;
    NSUInteger _refreshTicket;
    BOOL _urgentFramePending;
    CFTimeInterval _inputTime, _lastFrameTime;
    BOOL _loggedFirstFrame;
    BOOL _refreshEnqueued, _refreshBlocked, _backgroundHidden;
    BOOL _readPaused;
    BOOL _backpressureReported;
    BOOL _freshLaunchAwaitingPrompt;
    NSInteger _historyOffset;
    NSUInteger _historyGeneration;
    NSUInteger _submittedHistory, _bulkFrames, _lastScrollRows;
    CFTimeInterval _lastScrollDuration;
    CGFloat _scrollAccumulator;
    NSFont *_font, *_boldFont, *_italicFont;
    CGFloat _cellWidth, _cellHeight;
    uint32_t _currentFG, _currentBG;
    uint8_t _currentFlags;
    TDecoderState _decoder;
    BOOL _bracketedPaste, _cursorVisible;
    NSString *_keybindingCaptureToken;
    NSMutableDictionary<NSNumber *,NSDictionary *> *_attributeCache;
    NSMutableDictionary<NSNumber *,NSDictionary *> *_wideAttributeCache;
    NSMutableArray<NSString *> *_graphemes;
    NSMutableDictionary<NSString *,NSNumber *> *_graphemeIDs;
    uint64_t _graphemePairKeys[256];
    uint32_t _graphemePairValues[256];
    NSMutableDictionary<NSNumber *,NSString *> *_linksByCell;
    NSString *_currentLink;
    NSMutableArray<NSDictionary *> *_commandMarks;
    NSUInteger _kittyKeyboardFlags;
    NSUInteger _mainKittyKeyboardFlags, _alternateKittyKeyboardFlags;
    NSMutableArray<NSNumber *> *_mainKittyKeyboardStack, *_alternateKittyKeyboardStack;
    NSUInteger _modifyOtherKeys;
    BOOL _alternateScreen;
    BOOL _g0SpecialGraphics, _g1SpecialGraphics, _activeG1;
    uint8_t _charsetDesignation;
    BOOL _applicationCursorKeys;
    BOOL _autoWrap;
    BOOL _alternateScroll;
    BOOL _focusReporting;
    NSUInteger _mouseTrackingMode;
    BOOL _utf8Mouse;
    BOOL _sgrMouse;
    BOOL _urxvtMouse;
    BOOL _pixelMouse;
    BOOL _synchronizedUpdates;
    BOOL _inlineViewportMode;
    NSUInteger _inlineViewportTop;
    NSData *_primaryScreen;
    NSData *_primaryUnderlineStyles;
    NSDictionary *_primaryInlineImages;
    NSDictionary *_primaryKittyImageIDs;
    NSUInteger _primaryCols, _primaryRows, _primaryCursorX, _primaryCursorY;
    BOOL _accessibilityUpdatePending;
    BOOL _secureInputEnabled;
    BOOL _damageValid, _damageFull;
    NSUInteger _damageMinX, _damageMinY, _damageMaxX, _damageMaxY;
    NSPoint _selectionStart, _selectionEnd;
    BOOL _selecting, _hasSelection, _tileDragging;
    NSTrackingArea *_terminalMouseTrackingArea;
    BOOL _applicationMouseButtonDown;
    NSUInteger _applicationMouseButton;
    BOOL _hasLastMouseMotion;
    NSUInteger _lastMouseMotionX, _lastMouseMotionY, _lastMouseMotionCode;
    BOOL _hiddenPathDesired;
    NSInteger _hiddenPathApplied;
    NSUInteger _hiddenPathGeneration;
    uint32_t _palette256[256];
    CGFloat _cachedGlyphAdvance;
    CGGlyph _asciiGlyphMap[128];
    BOOL _canDrawFixedASCII;
    BOOL _palette256Valid;
    BOOL _cachedUnicodeRendering;
    BOOL _cachedOscIntegration;
    NSMutableDictionary *_inlineImages;
    NSMutableDictionary *_kittyImageIDs;
    NSMutableDictionary *_kittyStoredImages;
    NSMutableDictionary *_kittyPendingImages;
    NSMutableDictionary *_transparentKittyImages;
    NSMutableData *_kittyEncodedGraphic;
    NSString *_kittyGraphicHeader;
    BOOL _kittyEncodedAllZero;
    NSUInteger _kittyEncodedZeroPrefixLength;
    NSMutableDictionary *_animatedImages;
    dispatch_source_t _animationTimer;
    BOOL _cursorBlink;
    BOOL _cursorBlinkVisible;
    NSString *_applicationCursorStyle;
    NSAttributedString *_markedText;
    NSTextField *_imeView;
    dispatch_source_t _blinkTimer;
    BOOL _systemReduceMotion;
    NSString *_terminalTitle;
    uint8_t _currentUnderlineStyle;
    uint8_t *_underlineStyles;
    uint32_t _lastEmittedCodepoint;
    BOOL _hasLastEmittedCodepoint;
    NSString *_searchString;
    NSMutableArray *_searchResults;
    NSUInteger _searchIndex;
    NSTextField *_searchField;
    BOOL _searchActive;
    BOOL _searchCaseSensitive;
    NSTextField *_searchCounter;
    uint64_t _renderGeneration;
    uint32_t _unicodeWidthKeys[256];
    uint8_t _unicodeWidthValues[256];
    id<TRenderBackend> _renderBackend;
    TMetalRenderBackend *_metalBackend;
    TRenderSnapshot *_displaySnapshot;
#if TERMATICA_BENCHMARKS
    uint64_t _drawnGeneration,_echoGeneration;
    NSUInteger _echoColumn;
    double _drawnTime;
#endif
    NSUInteger _appKitCursorTransitionCount;
    TIntelCursorOverlayView *_intelCursorOverlay;
    NSUInteger _intelCursorOverlayUpdates;
    BOOL _metalFailed;
    NSUInteger _metalFailureCount;
    NSUInteger _metalQuarantineBypassCount;
    NSUInteger _metalRetryAttemptCount;
    NSUInteger _metalSuccessfulRetryCount;
    NSString *_requestedRenderer;
    NSString *_lastMetalFailureStage;
    CFAbsoluteTime _lastMetalFailureAt;
    CFAbsoluteTime _lastMetalRetryAt;
    NSUInteger _presentationRecoveryCount;
    NSMutableDictionary<NSString *,NSNumber *> *_presentationRecoveryReasons;
    NSNumber *_lastObservedScreenNumber;
    CGFloat _lastObservedBackingScale;
    NSUInteger _observedScreenChangeCount;
    NSUInteger _observedBackingScaleChangeCount;
    NSString *_lastPresentationRecovery;
    CFAbsoluteTime _lastPresentationRecoveryAt;
    double _lastSnapshotBuildMilliseconds;
    BOOL _presentationReady;
    BOOL _readSourceStarted;
    NSArray<NSNumber *> *_cachedPlainPalette;
    NSArray<NSData *> *_snapshotRows;
    NSDictionary *_snapshotStyle;
    NSUInteger _snapshotColumns;
    BOOL _liveSnapshot;
 }

- (instancetype)initWithFrame:(NSRect)frame config:(TConfig *)config {
    return [self initWithFrame:frame config:config deferPresentation:NO];
}
- (instancetype)initWithFrame:(NSRect)frame config:(TConfig *)config deferPresentation:(BOOL)deferPresentation {
    if ((self = [super initWithFrame:frame])) {
        _config = config; _master = -1; _pid = -1; _hiddenPathApplied=-1; _ioLock=[NSObject new];_parseQueue=dispatch_queue_create("com.termatica.core",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL,QOS_CLASS_USER_INTERACTIVE,0));
        TDecoderInit(&_decoder);_cursorVisible = YES;_autoWrap=YES;
        _currentFG = _currentBG = TDefaultColor;
        [self registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
        self.wantsLayer=[self.config.renderer isEqual:@"metal"]||getenv("TERMATICA_RENDERER")!=NULL;
        self.layerContentsRedrawPolicy=NSViewLayerContentsRedrawOnSetNeedsDisplay;
        if(TUseIntelCursorOverlay()){_intelCursorOverlay=[[TIntelCursorOverlayView alloc]initWithFrame:NSZeroRect];_intelCursorOverlay.wantsLayer=YES;_intelCursorOverlay.hidden=YES;_intelCursorOverlay.layer.zPosition=1000;_intelCursorOverlay.layer.actions=@{@"position":NSNull.null,@"bounds":NSNull.null,@"backgroundColor":NSNull.null,@"opacity":NSNull.null,@"hidden":NSNull.null};_intelCursorOverlay.accessibilityElement=NO;[self addSubview:_intelCursorOverlay positioned:NSWindowAbove relativeTo:nil];}
        _cols=80;_rows=24;_scrollBottom=23;
        if(!deferPresentation)[self preparePresentation];
        self.accessibilityLabel = @"Terminal";
    }
    return self;
}
- (void)preparePresentation {
    if(_presentationReady)return;
    _scratchLine=[NSMutableData data];_glyphScratch=[NSMutableData data];_colorScratch=[NSMutableData data];_inlineImages=[NSMutableDictionary dictionary];_kittyImageIDs=[NSMutableDictionary dictionary];_kittyStoredImages=[NSMutableDictionary dictionary];_kittyPendingImages=[NSMutableDictionary dictionary];_transparentKittyImages=[NSMutableDictionary dictionary];_kittyEncodedGraphic=[NSMutableData data];_animatedImages=[NSMutableDictionary dictionary];_searchResults=[NSMutableArray array];_attributeCache=[NSMutableDictionary dictionary];_wideAttributeCache=[NSMutableDictionary dictionary];_graphemes=[NSMutableArray array];_graphemeIDs=[NSMutableDictionary dictionary];_linksByCell=[NSMutableDictionary dictionary];_commandMarks=[NSMutableArray array];_mainKittyKeyboardStack=[NSMutableArray array];_alternateKittyKeyboardStack=[NSMutableArray array];
    [self reloadAppearance];
    [self configureRenderBackend];
    _presentationReady=YES;
    if(_readSource&&!_readSourceStarted){_readSourceStarted=YES;dispatch_resume(_readSource);}
}
- (void)dealloc {
    [self stopShellTerminating:YES];
    free(_cells);
    free(_rowOrder);
    TFreeHistory(_historyRows,_historyCapacity);
    free(_historyBlankRow);
    free(_underlineStyles);
    TDecoderDestroy(&_decoder);
    if(_animationTimer){dispatch_source_cancel(_animationTimer);_animationTimer=nil;}
    if(_blinkTimer){dispatch_source_cancel(_blinkTimer);_blinkTimer=nil;}
    [_renderBackend shutdown];
}
- (BOOL)acceptsFirstResponder { return YES; }
- (void)invalidateCursorPresentation {
    if(!NSThread.isMainThread){__weak typeof(self) weakSelf=self;dispatch_async(dispatch_get_main_queue(),^{[weakSelf invalidateCursorPresentation];});return;}
    if(!_renderBackend){[super setNeedsDisplay:YES];return;}
    @synchronized(self){[self markDamageX:_cursorX y:_cursorY width:1 height:1];}
    TRenderSnapshot *snapshot;@synchronized(self){snapshot=[self renderSnapshot];[self takeDamageRect];}[self presentTerminalSnapshot:snapshot];
}
- (void)updateIntelCursorOverlayForSnapshot:(TRenderSnapshot *)snapshot {
    if(!_intelCursorOverlay)return;if(!NSThread.isMainThread){__weak typeof(self) weakSelf=self;dispatch_async(dispatch_get_main_queue(),^{[weakSelf updateIntelCursorOverlayForSnapshot:snapshot];});return;}
    BOOL visible=!_metalBackend&&snapshot.isValid&&snapshot.cursorVisible&&self.activeTerminal&&self.window.isKeyWindow&&self.window.firstResponder==self;_intelCursorOverlayUpdates++;[CATransaction begin];[CATransaction setDisableActions:YES];if(!visible){_intelCursorOverlay.hidden=YES;[CATransaction commit];return;}NSRect frame=TCursorRect(snapshot);CGFloat scale=MAX((CGFloat)1,snapshot.metrics.scale),x0=round(NSMinX(frame)*scale)/scale,y0=round(NSMinY(frame)*scale)/scale,x1=round(NSMaxX(frame)*scale)/scale,y1=round(NSMaxY(frame)*scale)/scale;frame=NSMakeRect(x0,y0,MAX(1.0/scale,x1-x0),MAX(1.0/scale,y1-y0));NSString *style=snapshot.style[@"cursorStyle"]?:@"block";_intelCursorOverlay.frame=frame;_intelCursorOverlay.layer.backgroundColor=TColor([snapshot.style[@"cursor"] unsignedIntValue]).CGColor;_intelCursorOverlay.layer.opacity=[style isEqual:@"block"]?[snapshot.style[@"cursorBlockOpacity"] doubleValue]:0.96;_intelCursorOverlay.hidden=NO;[CATransaction commit];
}
- (void)presentTerminalSnapshot:(TRenderSnapshot *)snapshot {
    [self presentTerminalSnapshot:snapshot interactive:NO];
}
- (void)presentTerminalSnapshot:(TRenderSnapshot *)snapshot interactive:(BOOL)interactive {
    if(!snapshot.isValid||!_renderBackend)return;
    if(_metalBackend){
        [_metalBackend setInteractivePresentation:self.config.immediatePresentation||(interactive&&self.config.adaptivePresentation)];
        _displaySnapshot=snapshot;
        [self updateIntelCursorOverlayForSnapshot:snapshot];
    }
    [_renderBackend presentSnapshot:snapshot];
    if(!_loggedFirstFrame){_loggedFirstFrame=YES;TLog(@"first terminal frame submitted");}
}
- (void)setActiveTerminal:(BOOL)activeTerminal {
    if(_activeTerminal==activeTerminal)return;
    _activeTerminal=activeTerminal;
    [self startCursorBlink];
    [self invalidateCursorPresentation];
}
- (void)setTiledRendering:(BOOL)tiledRendering {
    if(_tiledRendering==tiledRendering)return;
    _tiledRendering=tiledRendering;
    // A layer-backed AppKit view can otherwise retain pixels from its old,
    // full-window backing store while the first tiled frame is resized.
    // Drop that store at the ownership transition and repaint every cell.
    if(self.wantsLayer){[CATransaction begin];[CATransaction setDisableActions:YES];self.layer.contents=nil;[CATransaction commit];}
    @synchronized(self){[self markAllDamage];}
    if(_presentationReady)[self refreshTextView];
}
- (void)updateIMEView {if(!_markedText.length){_imeView.hidden=YES;return;}if(!_imeView){_imeView=[NSTextField labelWithAttributedString:_markedText];_imeView.bordered=NO;_imeView.drawsBackground=YES;_imeView.wantsLayer=YES;_imeView.layer.cornerRadius=3;[self addSubview:_imeView];}_imeView.attributedStringValue=_markedText;_imeView.font=_font?:[NSFont monospacedSystemFontOfSize:self.config.fontSize weight:NSFontWeightRegular];_imeView.textColor=self.config.foreground;_imeView.backgroundColor=[self.config.background colorWithAlphaComponent:0.96];NSSize size=[_markedText.string sizeWithAttributes:@{NSFontAttributeName:_imeView.font}];CGFloat left=self.config.padding+self.leadingOverlayInset+_cursorX*_cellWidth,top=self.config.padding+self.topContentInset+_cursorY*_cellHeight;_imeView.frame=NSMakeRect(MIN(left,MAX(0,self.bounds.size.width-MAX(_cellWidth,size.width+8))),MIN(top,MAX(0,self.bounds.size.height-_cellHeight)),MAX(_cellWidth,size.width+8),_cellHeight);_imeView.hidden=NO;}
- (BOOL)hasMarkedText{return _markedText.length>0;}
- (NSRange)markedRange{return _markedText.length?NSMakeRange(0,_markedText.length):NSMakeRange(NSNotFound,0);}
- (NSRange)selectedRange{return NSMakeRange(NSNotFound,0);}
- (void)setMarkedText:(id)value selectedRange:(NSRange)selected replacementRange:(NSRange)replacement{if([value isKindOfClass:NSAttributedString.class])_markedText=[value copy];else _markedText=[[NSAttributedString alloc]initWithString:[value description]?:@""];[self updateIMEView];}
- (void)unmarkText{_markedText=nil;[self updateIMEView];}
- (NSArray<NSAttributedStringKey> *)validAttributesForMarkedText{return @[];}
- (NSAttributedString *)attributedSubstringForProposedRange:(NSRange)range actualRange:(NSRangePointer)actual{return nil;}
// A PTY write does not itself change any cells. Submitting the old
// screen here can put a full display cycle in front of the real echo.
- (void)clearSelectionAfterInput {
    @synchronized(self){
        if(!_hasSelection)return;
        _hasSelection=NO;
    }
    [self setNeedsDisplay:YES];
}
- (void)insertText:(id)value replacementRange:(NSRange)replacement{NSString *text=[value isKindOfClass:NSAttributedString.class]?[value string]:[value description];[self unmarkText];if(text.length){if(_kittyKeyboardFlags&8){NSString *points=(_kittyKeyboardFlags&16)?[self kittyTextCodepoints:text]:@"";[self sendString:points.length?[NSString stringWithFormat:@"\033[0;1;%@u",points]:@"\033[0;1u"];}else [self sendString:text];}[self clearSelectionAfterInput];}
- (NSUInteger)characterIndexForPoint:(NSPoint)point{return NSNotFound;}
- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actual{if(actual)*actual=range;NSRect cell=NSMakeRect(self.config.padding+self.leadingOverlayInset+_cursorX*_cellWidth,self.config.padding+self.topContentInset+_cursorY*_cellHeight,_cellWidth,_cellHeight);return [self.window convertRectToScreen:[self convertRect:cell toView:nil]];}
- (void)doCommandBySelector:(SEL)selector{if(selector==@selector(insertNewline:))[self sendString:@"\r"];else if(selector==@selector(deleteBackward:))[self sendString:@"\x7f"];else if(selector==@selector(insertTab:))[self sendString:@"\t"];else [self.nextResponder tryToPerform:selector with:self];}
- (void)disableSecureKeyboardInput {if(!NSThread.isMainThread){__weak typeof(self) weakSelf=self;dispatch_async(dispatch_get_main_queue(),^{[weakSelf disableSecureKeyboardInput];});return;}if(_secureInputEnabled){DisableSecureEventInput();_secureInputEnabled=NO;TLog(@"secure keyboard input disabled");}}
- (void)updateSecureKeyboardInput {if(!NSThread.isMainThread){__weak typeof(self) weakSelf=self;dispatch_async(dispatch_get_main_queue(),^{[weakSelf updateSecureKeyboardInput];});return;}int master=-1;@synchronized(_ioLock){master=_master;}struct termios attributes={0};BOOL shouldEnable=self.config.secureKeyboard&&self.window.firstResponder==self&&master>=0&&tcgetattr(master,&attributes)==0&&!(attributes.c_lflag&ECHO);if(shouldEnable&&!_secureInputEnabled){if(EnableSecureEventInput()==noErr){_secureInputEnabled=YES;TLog(@"secure keyboard input enabled while PTY echo is disabled");}}else if(!shouldEnable)[self disableSecureKeyboardInput];}
- (BOOL)becomeFirstResponder {BOOL accepted=[super becomeFirstResponder];if(accepted&&_focusReporting)[self sendString:@"\033[I"];if(accepted){[self updateSecureKeyboardInput];[self invalidateCursorPresentation];}return accepted;}
- (BOOL)resignFirstResponder {if(_focusReporting)[self sendString:@"\033[O"];[self disableSecureKeyboardInput];BOOL resigned=[super resignFirstResponder];if(resigned)[self invalidateCursorPresentation];return resigned;}
- (BOOL)acceptsFirstMouse:(NSEvent *)event {return YES;}
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return NO; }
// Metal owns its drawable. Avoid allocating a second, CPU-painted backing
// store underneath it when AppKit invalidates a window or a tile.
- (BOOL)wantsUpdateLayer {return _metalBackend!=nil;}
- (void)updateLayer {
    if(_metalBackend)self.layer.contents=nil;
    else [super updateLayer];
}
- (void)viewDidMoveToWindow {[super viewDidMoveToWindow];if(_presentationReady&&self.window)[self recoverPresentationAfterLifecycleChange:@"view-window"];}
- (void)viewDidChangeBackingProperties {[super viewDidChangeBackingProperties];[self recoverPresentationAfterLifecycleChange:@"view-backing-scale"];}
- (void)recoverPresentationAfterLifecycleChange {[self recoverPresentationAfterLifecycleChange:@"manual"];}
- (void)recoverPresentationAfterLifecycleChange:(NSString *)reason {
    if(!_presentationReady)return;
    _presentationRecoveryCount++;
    _lastPresentationRecovery=reason.length?[reason copy]:@"unknown";
    if(!_presentationRecoveryReasons)_presentationRecoveryReasons=[NSMutableDictionary dictionary];_presentationRecoveryReasons[_lastPresentationRecovery]=@([_presentationRecoveryReasons[_lastPresentationRecovery] unsignedIntegerValue]+1);
    NSScreen *screen=self.window.screen;NSNumber *screenNumber=screen.deviceDescription[@"NSScreenNumber"];CGFloat backingScale=screen?MAX(1,screen.backingScaleFactor):0;if(_lastObservedScreenNumber&&screenNumber&&![_lastObservedScreenNumber isEqual:screenNumber])_observedScreenChangeCount++;if(_lastObservedBackingScale>0&&backingScale>0&&fabs(_lastObservedBackingScale-backingScale)>0.001)_observedBackingScaleChangeCount++;if(screenNumber)_lastObservedScreenNumber=screenNumber;if(backingScale>0)_lastObservedBackingScale=backingScale;
    _lastPresentationRecoveryAt=CFAbsoluteTimeGetCurrent();
    [self configureRenderBackend];
    @synchronized(self){[self markAllDamage];}
    [self refreshTextView];
}
- (BOOL)usesMetalRenderer {return _metalBackend!=nil;}
// The live viewport has no history indicator. Repeated log lines can
// advance the history ring without changing any visible cell.
static BOOL TLiveDamage(TRenderSnapshot *a,TRenderSnapshot *b,NSRange *columns){
    if(!a.isValid||!b.isValid||b.fullDamage||a.historyOffset||b.historyOffset||
       a.images.count||b.images.count||a.cursorVisible!=b.cursorVisible||
       a.cursorX!=b.cursorX||a.cursorY!=b.cursorY||a.style!=b.style)return NO;
    TRenderMetrics m=a.metrics,n=b.metrics;
    if(memcmp(&m,&n,sizeof(m))||![a.underlineStyles isEqual:b.underlineStyles]||
       ![a.selectionMask isEqual:b.selectionMask]||![a.searchMask isEqual:b.searchMask]||
       ![a.linkMask isEqual:b.linkMask]||![a.links isEqual:b.links]||
       ![a.graphemes isEqual:b.graphemes])return NO;
    NSUInteger lo=m.columns,hi=0;
    BOOL colorize=[b.style[@"colorize"] boolValue];
    for(NSUInteger y=0;y<m.rows;y++){
        const TCell *left=[a cellsForRow:y],*right=[b cellsForRow:y];
        if(left==right||!memcmp(left,right,m.columns*sizeof(TCell)))continue;
        if(!columns)return NO;
        // Bound horizontal invalidation only for simple, unshaped text.
        // A token boundary can change colors all the way to the right.
        for(NSUInteger x=0;x<m.columns;x++){
            TCell l=left[x],r=right[x];
            if(l.flags||r.flags||l.ch>126||r.ch>126)return NO;
            if(l.ch==r.ch&&l.fg==r.fg&&l.bg==r.bg)continue;
            if(colorize&&((l.ch<=32)!=(r.ch<=32)))return NO;
            lo=MIN(lo,x);hi=MAX(hi,x+1);
        }
    }
    if(columns)*columns=hi?NSMakeRange(lo,hi-lo):NSMakeRange(0,0);
    return YES;
}
- (void)setNeedsDisplay:(BOOL)flag {
    if(flag&&_renderBackend){
        @synchronized(self){[self markAllDamage];}
        if(_metalBackend)[self refreshTextView];
        else{TRenderSnapshot *snapshot;@synchronized(self){snapshot=[self renderSnapshot];[self takeDamageRect];}[self presentTerminalSnapshot:snapshot];}
        return;
    }
    [super setNeedsDisplay:flag];
}
- (void)markDamageX:(NSUInteger)x y:(NSUInteger)y width:(NSUInteger)width height:(NSUInteger)height __attribute__((objc_direct)) {
    if(!width||!height||!_cols||!_rows)return;NSUInteger maxX=MIN(_cols,x+width),maxY=MIN(_rows,y+height);if(x>=maxX||y>=maxY)return;
    if(!_damageValid){_damageValid=YES;_damageMinX=x;_damageMinY=y;_damageMaxX=maxX;_damageMaxY=maxY;}
    else{_damageMinX=MIN(_damageMinX,x);_damageMinY=MIN(_damageMinY,y);_damageMaxX=MAX(_damageMaxX,maxX);_damageMaxY=MAX(_damageMaxY,maxY);}
}
- (void)markAllDamage __attribute__((objc_direct)) {_damageValid=YES;_damageFull=YES;_damageMinX=_damageMinY=0;_damageMaxX=_cols;_damageMaxY=_rows;}
- (NSRect)takeDamageRect __attribute__((objc_direct)) {
    @synchronized(self){if(!_damageValid)return NSZeroRect;NSRect rect;if(_damageFull)rect=self.bounds;else{CGFloat pad=self.config.padding+self.leadingOverlayInset,top=self.config.padding+self.topContentInset;rect=NSMakeRect(pad+_damageMinX*_cellWidth,top+_damageMinY*_cellHeight,MAX(1,(_damageMaxX-_damageMinX)*_cellWidth),MAX(1,(_damageMaxY-_damageMinY)*_cellHeight));rect=NSIntersectionRect(NSInsetRect(rect,-1,-1),self.bounds);}_damageValid=_damageFull=NO;return rect;}
}
- (void)configureRenderBackend {
    if(!NSThread.isMainThread){__weak typeof(self) weakSelf=self;dispatch_async(dispatch_get_main_queue(),^{[weakSelf configureRenderBackend];});return;}
    const char *override=getenv("TERMATICA_RENDERER");NSString *desired=override&&*override?[NSString stringWithUTF8String:override]:self.config.renderer;
    if(![@[@"appkit",@"metal"] containsObject:desired])desired=@"appkit";
    _requestedRenderer=[desired copy];
    if([desired isEqual:@"appkit"])_metalFailed=NO;
    TRenderMetrics metrics={_rows,_cols,_cellWidth,_cellHeight,self.window.screen.backingScaleFactor?:NSScreen.mainScreen.backingScaleFactor?:1,self.bounds.size.width,self.bounds.size.height};
    if(!metrics.rows||!metrics.columns||metrics.viewportWidth<=0||metrics.viewportHeight<=0)return;
    if([desired isEqual:@"metal"]&&_metalFailed&&[_renderBackend.name isEqual:@"appkit"]){
        NSError *error=nil;if([_renderBackend configureWithMetrics:metrics error:&error]){_metalQuarantineBypassCount++;TLog(@"Metal retry quarantined; AppKit reconfigured (bypass %lu)",(unsigned long)_metalQuarantineBypassCount);return;}
        [_renderBackend shutdown];_renderBackend=nil;
    }
    if(_renderBackend&&[_renderBackend.name isEqual:desired]&&!([desired isEqual:@"metal"]&&_metalFailed)){
        NSError *error=nil;if([_renderBackend configureWithMetrics:metrics error:&error]){if(_metalBackend)[_metalBackend setPresentationFrame:self.bounds scale:metrics.scale];return;}
        [self fallbackToAppKitForError:error];return;
    }
    [_renderBackend shutdown];_renderBackend=nil;_metalBackend=nil;
    if([desired isEqual:@"metal"]&&!_metalFailed){
        self.wantsLayer=YES;
        NSError *error=nil;TMetalRenderBackend *backend=[[TMetalRenderBackend alloc]initWithHostView:self immediate:self.config.immediatePresentation error:&error];
        if(backend&&[backend configureWithMetrics:metrics error:&error]){
            __weak typeof(self) weakSelf=self;backend.failureHandler=^(NSError *failure){[weakSelf fallbackToAppKitForError:failure];};backend.redrawRequested=^{__strong typeof(weakSelf) self=weakSelf;if(!self)return;@synchronized(self){[self markAllDamage];}[self refreshTextView];};
            _metalBackend=backend;_renderBackend=backend;self.layer.contents=nil;[self markAllDamage];[self refreshTextView];TLog(@"renderer selected: metal");return;
        }
        _metalFailed=YES;_metalFailureCount++;_lastMetalFailureStage=@"initialization";_lastMetalFailureAt=CFAbsoluteTimeGetCurrent();TLog(@"Metal renderer unavailable: %@",error.localizedDescription?:@"unknown error");
    }
    __weak typeof(self) weakSelf=self;
    TAppKitRenderBackend *appkit=[[TAppKitRenderBackend alloc]initWithPresentHandler:^(TRenderSnapshot *snapshot){__strong typeof(weakSelf) self=weakSelf;if(!self)return;TRenderSnapshot *previous=self->_displaySnapshot;BOOL cursorTransition=!previous||previous.cursorVisible!=snapshot.cursorVisible||previous.cursorX!=snapshot.cursorX||previous.cursorY!=snapshot.cursorY||![previous.style[@"cursorStyle"] isEqual:snapshot.style[@"cursorStyle"]];NSRange rows=snapshot.fullDamage?NSMakeRange(0,snapshot.metrics.rows):snapshot.damagedRows;CGFloat top=[snapshot.style[@"top"] doubleValue];NSRect damage=rows.length?NSMakeRect(0,top+rows.location*snapshot.metrics.cellHeight,self.bounds.size.width,rows.length*snapshot.metrics.cellHeight):NSZeroRect;
        NSRange columns;
        if(self->_canDrawFixedASCII&&TLiveDamage(previous,snapshot,&columns)&&columns.length){
            CGFloat width=snapshot.metrics.cellWidth;
            CGFloat glow=[snapshot.style[@"glow"] doubleValue];
            CGFloat margin=glow>0?ceil(3*(1+glow*3)/MAX(1,width))+1:1;
            damage.origin.x=[snapshot.style[@"left"] doubleValue]+(columns.location-margin)*width;
            damage.size.width=(columns.length+2*margin)*width;
        }else{
            if(previous.cursorVisible)damage=NSUnionRect(damage,NSInsetRect(TCursorRect(previous),-1,-1));
            if(snapshot.cursorVisible)damage=NSUnionRect(damage,NSInsetRect(TCursorRect(snapshot),-1,-1));
        }
        self->_displaySnapshot=snapshot;if(cursorTransition)self->_appKitCursorTransitionCount++;[self updateIntelCursorOverlayForSnapshot:snapshot];if(NSIsEmptyRect(damage))damage=self.bounds;[self setNeedsDisplayInRect:NSIntersectionRect(damage,self.bounds)];}];
    NSError *error=nil;[appkit configureWithMetrics:metrics error:&error];_renderBackend=appkit;self.wantsLayer=self.tiledRendering;[self markAllDamage];[self refreshTextView];TLog(@"renderer selected: appkit");
}
- (void)fallbackToAppKitForError:(NSError *)error {
    if(!NSThread.isMainThread){__weak typeof(self) weakSelf=self;dispatch_async(dispatch_get_main_queue(),^{[weakSelf fallbackToAppKitForError:error];});return;}
    TLog(@"Metal renderer failure, falling back to AppKit: %@",error.localizedDescription?:@"unknown error");_metalFailed=YES;_metalFailureCount++;_lastMetalFailureStage=@"runtime";_lastMetalFailureAt=CFAbsoluteTimeGetCurrent();[_renderBackend shutdown];_renderBackend=nil;_metalBackend=nil;
    __weak typeof(self) weakSelf=self;TAppKitRenderBackend *appkit=[[TAppKitRenderBackend alloc]initWithPresentHandler:^(TRenderSnapshot *snapshot){__strong typeof(weakSelf) self=weakSelf;if(!self)return;self->_displaySnapshot=snapshot;[self updateIntelCursorOverlayForSnapshot:snapshot];[self setNeedsDisplayInRect:self.bounds];}];
    TRenderMetrics metrics={_rows,_cols,_cellWidth,_cellHeight,self.window.screen.backingScaleFactor?:NSScreen.mainScreen.backingScaleFactor?:1,self.bounds.size.width,self.bounds.size.height};[appkit configureWithMetrics:metrics error:nil];_renderBackend=appkit;BOOL retainLayer=self.tiledRendering||self.layer.animationKeys.count>0;self.layer.contents=nil;self.wantsLayer=retainLayer;[self markAllDamage];[self presentTerminalSnapshot:[self renderSnapshot]];
}
- (NSDictionary *)retryMetalRenderer {
    if(!NSThread.isMainThread){__block NSDictionary *result=nil;dispatch_sync(dispatch_get_main_queue(),^{result=[self retryMetalRenderer];});return result;}
    NSString *requested=_requestedRenderer?:self.config.renderer?:@"appkit",*before=_renderBackend.name?:@"none";
    if(![requested isEqual:@"metal"])return @{@"attempted":@NO,@"recovered":@NO,@"status":@"metal-not-requested",@"before":before,@"after":before};
    if(!_metalFailed)return @{@"attempted":@NO,@"recovered":@NO,@"status":@"not-quarantined",@"before":before,@"after":before};
    _metalRetryAttemptCount++;_lastMetalRetryAt=CFAbsoluteTimeGetCurrent();_metalFailed=NO;
    [self configureRenderBackend];
    NSString *after=_renderBackend.name?:@"none";BOOL recovered=[after isEqual:@"metal"]&&!_metalFailed;if(recovered)_metalSuccessfulRetryCount++;else if(!_metalFailed){_metalFailed=YES;_metalFailureCount++;_lastMetalFailureStage=@"initialization";_lastMetalFailureAt=CFAbsoluteTimeGetCurrent();}
    [self invalidateCursorPresentation];
    TLog(@"explicit Metal retry %@ (attempt %lu, renderer %@ -> %@)",recovered?@"recovered":@"remained quarantined",(unsigned long)_metalRetryAttemptCount,before,after);
    return @{@"attempted":@YES,@"recovered":@(recovered),@"status":recovered?@"recovered":@"still-quarantined",@"before":before,@"after":after};
}
- (uint64_t)presentFrameForBenchmark {
    @synchronized(self){[self markAllDamage];}
    CFAbsoluteTime start=CFAbsoluteTimeGetCurrent();TRenderSnapshot *snapshot=[self renderSnapshot];_lastSnapshotBuildMilliseconds=(CFAbsoluteTimeGetCurrent()-start)*1000.0;[self takeDamageRect];[self presentTerminalSnapshot:snapshot];return snapshot.generation;
}
- (uint64_t)presentFrameForBenchmarkWithScrollDelta:(NSInteger)delta {
    @synchronized(self){_historyOffset=MAX(0,MIN((NSInteger)_historyCount,_historyOffset+delta));_hasSelection=NO;[self markAllDamage];}
    return [self presentFrameForBenchmark];
}
- (void)reloadAppearance {
    @synchronized(self) {
    if(_historyCount>self.config.scrollback){
        NSUInteger drop=_historyCount-self.config.scrollback;
        for(NSUInteger i=0;i<drop;i++){
            THistoryRow *row=&_historyRows[(_historyStart+i)%_historyCapacity];
            free(row->storage);*row=(THistoryRow){0};
        }
        _historyStart=(_historyStart+drop)%_historyCapacity;_historyCount=self.config.scrollback;[self discardSelectionDocumentRows:drop];
    }
    [_attributeCache removeAllObjects];[_wideAttributeCache removeAllObjects];_cachedPlainPalette=nil;_snapshotStyle=nil;
    _cachedUnicodeRendering = self.config.unicodeRendering;
    _cachedOscIntegration = self.config.oscIntegration;
    _font = [NSFont fontWithName:self.config.fontName size:self.config.fontSize] ?: [NSFont monospacedSystemFontOfSize:self.config.fontSize weight:NSFontWeightRegular];
    if(self.config.fontFeatures.count){
        NSMutableArray *features=[NSMutableArray array];
        for(NSString *fn in self.config.fontFeatures){
            NSNumber *ft=nil,*fs=nil;
            if([fn isEqualToString:@"liga"]){ft=@(1);fs=@(2);}else if([fn isEqualToString:@"calt"]){ft=@(0);fs=@(1);}else if([fn isEqualToString:@"ss01"]){ft=@(12);fs=@(0);}else if([fn isEqualToString:@"ss02"]){ft=@(13);fs=@(0);}else if([fn isEqualToString:@"zero"]){ft=@(6);fs=@(3);}
            if(ft&&fs)[features addObject:@{(__bridge NSString *)kCTFontFeatureTypeIdentifierKey:ft,(__bridge NSString *)kCTFontFeatureSelectorIdentifierKey:fs}];
        }
        if(features.count){
            NSDictionary *attrs=@{(__bridge NSString *)kCTFontNameAttribute:_font.fontName,(__bridge NSString *)kCTFontFeaturesAttribute:features,(__bridge NSString *)kCTFontSizeAttribute:@(self.config.fontSize)};
            CTFontDescriptorRef desc=CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)attrs);
            if(desc){CTFontRef ctFont=CTFontCreateWithFontDescriptor(desc,self.config.fontSize,NULL);if(ctFont){_font=CFBridgingRelease(ctFont);}CFRelease(desc);}
        }
    }
    NSFontManager *fm = NSFontManager.sharedFontManager;
    _boldFont = [fm convertFont:_font toHaveTrait:NSBoldFontMask] ?: _font;
    _italicFont = [fm convertFont:_font toHaveTrait:NSItalicFontMask] ?: _font;
    NSDictionary *a = @{NSFontAttributeName:_font};
    NSSize size = [@"M" sizeWithAttributes:a];
    _cachedGlyphAdvance = size.width;
    unichar printable[95];
    for(NSUInteger i=0;i<95;i++)printable[i]=(unichar)(i+32);
    _canDrawFixedASCII=!self.config.fontFeatures.count&&_font.isFixedPitch&&
        CTFontGetGlyphsForCharacters((__bridge CTFontRef)_font,printable,_asciiGlyphMap+32,95);
    _cellWidth = ceil(size.width);
    _cellHeight = ceil(_font.ascender - _font.descender + _font.leading + 2);
    for (NSUInteger i = 0; i < 16; i++) _palette256[i] = i < self.config.palette.count ? TRGB(self.config.palette[i]) : 0;
    const int levels[6] = {0,95,135,175,215,255};
    for (NSUInteger i = 16; i < 232; i++) { NSUInteger q=i-16,r=q/36,g=(q/6)%6,b=q%6; _palette256[i]=((uint32_t)levels[r]<<16)|((uint32_t)levels[g]<<8)|(uint32_t)levels[b]; }
    for (NSUInteger i = 232; i < 256; i++) { int v=8+(i-232)*10; _palette256[i]=((uint32_t)v<<16)|((uint32_t)v<<8)|(uint32_t)v; }
    _palette256Valid = YES;
    [self markAllDamage];
    [self resizeGrid];
    if(_renderBackend){[_renderBackend invalidateCaches];[self configureRenderBackend];}
    [self refreshTextView];
    [self setNeedsDisplay:YES];
    }
}
- (void)releaseAnimationLayer {if(self.layer.animationKeys.count){__weak TTerminalView *weakSelf=self;dispatch_after(dispatch_time(DISPATCH_TIME_NOW,80*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[weakSelf releaseAnimationLayer];});return;}[self.layer removeAllAnimations];self.wantsLayer=self.tiledRendering||[self usesMetalRenderer];}
- (TCell)blankCell { return (TCell){ .ch=' ', .fg=TDefaultColor, .bg=TDefaultColor, .flags=0 }; }
- (NSUInteger)physicalRowForRow:(NSUInteger)row {return _rowOrder?_rowOrder[row]:row;}
- (TCell *)cellsForRow:(NSUInteger)row {return _cells+[self physicalRowForRow:row]*_cols;}
- (void)resetRowOrder {if(_rowOrder)for(NSUInteger row=0;row<_rows;row++)_rowOrder[row]=row;}
- (void)normalizeRows {
    if(!_cells||!_rowOrder)return;BOOL orderedAlready=YES;for(NSUInteger row=0;row<_rows;row++)if(_rowOrder[row]!=row){orderedAlready=NO;break;}if(orderedAlready)return;
    TCell *ordered=malloc(_rows*_cols*sizeof(TCell));uint8_t *orderedUnderlines=_underlineStyles?malloc(_rows*_cols):NULL;if(!ordered||(_underlineStyles&&!orderedUnderlines)){free(ordered);free(orderedUnderlines);return;}
    for(NSUInteger y=0;y<_rows;y++){NSUInteger physical=_rowOrder[y];memcpy(ordered+y*_cols,_cells+physical*_cols,_cols*sizeof(TCell));if(orderedUnderlines)memcpy(orderedUnderlines+y*_cols,_underlineStyles+physical*_cols,_cols);}
    free(_cells);_cells=ordered;if(orderedUnderlines){free(_underlineStyles);_underlineStyles=orderedUnderlines;}[self resetRowOrder];/* Link keys are physical cell indexes. Clearing is safer than leaving a stale URL attached after materialization. */[_linksByCell removeAllObjects];
}
- (void)clearPhysicalRow:(NSUInteger)physical {
    TCell *row=_cells+physical*_cols;if(_historyBlankRow)memcpy(row,_historyBlankRow,_cols*sizeof(TCell));else{TCell blank=[self blankCell];for(NSUInteger x=0;x<_cols;x++)row[x]=blank;}
    if(_underlineStyles)memset(_underlineStyles+physical*_cols,0,_cols);if(_cachedOscIntegration&&_linksByCell.count)for(NSUInteger x=0;x<_cols;x++)[_linksByCell removeObjectForKey:@(physical*_cols+x)];
}
- (NSUInteger)rotateRowsUpFrom:(NSUInteger)top to:(NSUInteger)bottom {
    NSUInteger reused=_rowOrder[top];if(bottom>top)memmove(_rowOrder+top,_rowOrder+top+1,(bottom-top)*sizeof(NSUInteger));_rowOrder[bottom]=reused;return reused;
}
- (NSUInteger)rotateRowsDownFrom:(NSUInteger)top to:(NSUInteger)bottom {
    NSUInteger reused=_rowOrder[bottom];if(bottom>top)memmove(_rowOrder+top+1,_rowOrder+top,(bottom-top)*sizeof(NSUInteger));_rowOrder[top]=reused;return reused;
}
- (void)ensureBlankRow {
    if(_cols==0)return;
    if(_historyBlankRow&&_historyBlankCols==_cols&&_historyBlankValid)return;
    free(_historyBlankRow);_historyBlankRow=malloc(_cols*sizeof(TCell));
    _historyBlankCols=_historyBlankRow?_cols:0;if(_historyBlankRow){TCell blank=[self blankCell];for(NSUInteger i=0;i<_cols;i++)_historyBlankRow[i]=blank;_historyBlankValid=YES;}
}
- (void)discardSelectionDocumentRows:(NSUInteger)rows {
    if(!_hasSelection||!rows)return;
    NSInteger start=(NSInteger)_selectionStart.y,end=(NSInteger)_selectionEnd.y;
    if(start<(NSInteger)rows&&end<(NSInteger)rows){_hasSelection=NO;_selecting=NO;return;}
    _selectionStart.y=MAX(0,start-(NSInteger)rows);
    _selectionEnd.y=MAX(0,end-(NSInteger)rows);
}
- (void)addHistoryCells:(const TCell *)cells count:(NSUInteger)count __attribute__((objc_direct)) {
    NSUInteger limit=self.config.scrollback;if(!limit){[self discardSelectionDocumentRows:1];[self ensureBlankRow];return;}
    NSUInteger cols=_cols,len=MIN(count,cols);
    [self ensureBlankRow];
    if(len==0||!_historyBlankRow)return;
    if(_historyCount==_historyCapacity&&_historyCapacity<limit){
        NSUInteger capacity=MIN(limit,MAX((NSUInteger)256,_historyCapacity*2));
        THistoryRow *rows=calloc(capacity,sizeof(*rows));
        if(!rows)return;
        for(NSUInteger i=0;i<_historyCount;i++)rows[i]=_historyRows[(_historyStart+i)%_historyCapacity];
        free(_historyRows);_historyRows=rows;_historyCapacity=capacity;_historyStart=0;
    }
    // As before, commit a narrower history width only on the next append.
    if(cols<_historyCols){
        for(NSUInteger i=0;i<_historyCount;i++){
            THistoryRow *row=&_historyRows[(_historyStart+i)%_historyCapacity];
            if(row->count<cols)continue;
            row->count=(uint32_t)cols;
            if(row->byteCells)continue; // Cannot contain wide or styled cells.
            TCell last={0};
            if(row->packedWidth)memcpy(&last,(uint32_t *)row->storage+cols-1,4);
            else last=((TCell *)row->storage)[cols-1];
            if(last.flags&TWide)row->count--;
        }
    }
    _historyCols=cols;
    THistoryRow *row=&_historyRows[(_historyStart+_historyCount)%_historyCapacity];
    NSUInteger changes=0;
    BOOL byteCells=cells[0].ch<=255&&!cells[0].flags;
    for(NSUInteger x=1;x<len;x++){
        byteCells&=cells[x].ch<=255&&!cells[x].flags;
        changes+=cells[x].fg!=cells[x-1].fg||cells[x].bg!=cells[x-1].bg;
    }
    NSUInteger wordsUsed=byteCells?(len+3)/4:len;
    size_t compact=wordsUsed*sizeof(uint32_t)+changes*sizeof(THistoryColor);
    BOOL packed=compact<len*sizeof(TCell);
    size_t bytes=packed?compact:len*sizeof(TCell);
    if(bytes>row->capacity||row->capacity>MAX(256,bytes*4)){
        void *next=malloc(bytes);
        if(!next)return;
        free(row->storage);row->storage=next;row->capacity=(uint32_t)bytes;
    }
    row->count=(uint32_t)len;
    row->packedWidth=packed?(uint32_t)wordsUsed:0;
    row->byteCells=packed&&byteCells;
    row->changes=packed?(uint32_t)changes:0;
    if(packed){
        row->fg=cells[0].fg;row->bg=cells[0].bg;
        uint32_t *words=row->storage;
        if(byteCells){
            uint8_t *bytes=row->storage;
            for(NSUInteger x=0;x<len;x++)bytes[x]=(uint8_t)cells[x].ch;
        }else for(NSUInteger x=0;x<len;x++)memcpy(words+x,cells+x,4);
        if(changes){
            THistoryColor *runs=(THistoryColor *)(words+wordsUsed);
            for(NSUInteger x=1;x<len;x++){
                if(cells[x].fg!=cells[x-1].fg||cells[x].bg!=cells[x-1].bg)
                    *runs++=(THistoryColor){(uint32_t)x,cells[x].fg,cells[x].bg};
            }
        }
    }else memcpy(row->storage,cells,bytes);
    _historyGeneration++;
    if(_historyCount<limit)_historyCount++;
    else{_historyStart=(_historyStart+1)%_historyCapacity;[self discardSelectionDocumentRows:1];}
}
- (void)clearHistory {
    TFreeHistory(_historyRows,_historyCapacity);_historyRows=NULL;
    _historyStart=_historyCapacity=_historyCount=_historyCols=0;
    _historyOffset=0;_hasSelection=NO;_selecting=NO;
}
- (void)resizeGrid {
    @synchronized(self) {
    CGFloat topInset=self.topContentInset,bottomInset=self.safeAreaInsets.bottom;
    CGFloat availableWidth=MAX(0.0,self.bounds.size.width-self.config.padding*2-self.leadingOverlayInset);
    CGFloat availableHeight=MAX(0.0,self.bounds.size.height-self.config.padding*2-topInset-bottomInset);
    NSUInteger cols=MAX((NSUInteger)2,(NSUInteger)floor(availableWidth/MAX(1.0,_cellWidth)));
    NSUInteger rows=MAX((NSUInteger)2,(NSUInteger)floor(availableHeight/MAX(1.0,_cellHeight)));
    if(cols == _cols && rows == _rows) return;
    _hasSelection=NO;_selecting=NO;
    NSUInteger oldCols=_cols;
    TCell *next = calloc(cols * rows, sizeof(TCell));
    uint8_t *nextUnderlines=calloc(cols*rows,sizeof(uint8_t));
    if(!next||!nextUnderlines){free(next);free(nextUnderlines);return;}
    NSMutableDictionary<NSNumber *,NSString *> *nextLinks=[NSMutableDictionary dictionary];
    TCell blank = [self blankCell];
    for (NSUInteger i = 0; i < cols * rows; i++) next[i] = blank;
    if (_cells) {
        NSUInteger copyRows = MIN(rows, _rows), copyCols = MIN(cols, _cols);
        for (NSUInteger y = 0; y < copyRows; y++){
            NSUInteger physical=[self physicalRowForRow:y];
            memcpy(next + y * cols, [self cellsForRow:y], copyCols * sizeof(TCell));
            if(_underlineStyles)memcpy(nextUnderlines+y*cols,_underlineStyles+physical*oldCols,copyCols);
            if(_linksByCell.count)for(NSUInteger x=0;x<copyCols;x++){NSString *link=_linksByCell[@(physical*oldCols+x)];if(link)nextLinks[@(y*cols+x)]=link;}
        }
        free(_cells);
    }
    _cells = next; _cols = cols; _rows = rows;free(_rowOrder);_rowOrder=malloc(rows*sizeof(NSUInteger));[self resetRowOrder];free(_underlineStyles);_underlineStyles=nextUnderlines;_linksByCell=nextLinks;_historyBlankValid=NO;[self ensureBlankRow];
    for(NSUInteger y=0;y<rows;y++)for(NSUInteger x=0;x<cols;x++){
        TCell *cell=_cells+y*cols+x;BOOL validWide=(cell->flags&TWide)&&x+1<cols&&(_cells[y*cols+x+1].flags&TContinuation),validContinuation=(cell->flags&TContinuation)&&x&&(_cells[y*cols+x-1].flags&TWide);
        if((cell->flags&TWide)&&validWide){x++;continue;}
        if((cell->flags&(TWide|TContinuation))&&!validWide&&!validContinuation){*cell=blank;_underlineStyles[y*cols+x]=0;[_linksByCell removeObjectForKey:@(y*cols+x)];}
    }
    _cursorX = MIN(_cursorX, cols - 1); _cursorY = MIN(_cursorY, rows - 1);
    _scrollTop = 0; _scrollBottom = rows - 1;
    [self markAllDamage];
    if (_master >= 0) {
        struct winsize ws = { .ws_row=(unsigned short)rows, .ws_col=(unsigned short)cols,
                              .ws_xpixel=(unsigned short)self.bounds.size.width, .ws_ypixel=(unsigned short)self.bounds.size.height };
        ioctl(_master, TIOCSWINSZ, &ws);
    }
    }
}
- (void)setFrameSize:(NSSize)newSize { [super setFrameSize:newSize]; if(_presentationReady&&newSize.width>100&&newSize.height>80){[self resizeGrid];[self configureRenderBackend];} }
- (BOOL)startShell {
    if (_pid > 0) return YES;
    _freshLaunchAwaitingPrompt=self.config.shellIntegration;
    TLog(@"PTY preparation started");
    if(TLaunchingChild>0&&self.config==TLaunchingConfig&&!self.launchDirectory.length){
        _pid=TLaunchingChild;_master=TLaunchingMaster;
        struct winsize actual={.ws_row=(unsigned short)_rows,.ws_col=(unsigned short)_cols};
        ioctl(_master,TIOCSWINSZ,&actual);
        TLaunchingChild=TLaunchingMaster=-1;TLaunchingConfig=nil;
    }else{
        struct winsize ws={.ws_row=(unsigned short)_rows,.ws_col=(unsigned short)_cols};
        _pid=TSpawnShell(self.config,self.launchDirectory,&_master,ws);
    }
    if(_pid<0)return NO;
    fcntl(_master, F_SETFL, O_NONBLOCK);
    _profileIO=getenv("TERMATICA_PROFILE")!=NULL;
    _pendingHead=_pendingBytes=_nextReadSize=0;
    _pendingChunks=[NSMutableArray array];
    TLog(@"PTY child forked");
    TLog(@"started %@ as pid %d on pty %d (%lux%lu)", self.config.shell, _pid, _master, _cols, _rows);
    __weak typeof(self) weakSelf = self;
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, _master, 0, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0));
    _readSource=source;
    dispatch_source_set_event_handler(source, ^{
        @autoreleasepool {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            int master=-1;@synchronized(self->_ioLock){if(self->_readSource!=source)return;master=self->_master;}
            // Bound time under the parser lock and avoid megabyte allocations for keystrokes.
            NSUInteger available=MAX(dispatch_source_get_data(source),self->_nextReadSize);
            NSUInteger capacity=available<=16384?16384:65536;
            uint8_t *buffer=malloc(capacity);
            if(!buffer)return;
            NSUInteger length=0,retries=0,reads=0;BOOL reachedEOF=NO;int readError=0;
            while(length<capacity){
                reads++;
                ssize_t n=read(master,buffer+length,capacity-length);
                if(n>0){length+=(NSUInteger)n;retries=0;continue;}
                if(n<0&&errno==EINTR)continue;
                // Bridge short writer scheduling gaps only during bulk output.
                // One handler yields after 64 KiB, or 24 empty reads in a row.
                if(n<0&&errno==EAGAIN&&length>=1024&&retries++<24)continue;
                if(n==0)reachedEOF=YES;
                else if(errno!=EAGAIN&&errno!=EWOULDBLOCK)readError=errno;
                break;
            }
            self->_nextReadSize=length==capacity?65536:0;
            if (length > 0) {
                NSData *chunk;
                if(length<capacity/2){chunk=[NSData dataWithBytes:buffer length:length];free(buffer);}
                else chunk=[NSData dataWithBytesNoCopy:buffer length:length freeWhenDone:YES];
                buffer=NULL;
                BOOL schedule=NO;@synchronized(self->_ioLock){if(self->_readSource!=source)return;[self->_pendingChunks addObject:chunk];self->_pendingBytes+=length;
                if(self->_profileIO){
                    self->_profileBytes+=length;self->_profileReads+=reads;self->_profileChunks++;
                    self->_profileQueueHigh=MAX(self->_profileQueueHigh,self->_pendingBytes);
                }
                if((self->_pendingBytes>=4194304||self->_pendingChunks.count-self->_pendingHead>=1024)&&!self->_readPaused){self->_readPaused=YES;dispatch_suspend(source);if(!self->_backpressureReported){self->_backpressureReported=YES;TLog(@"PTY backpressure active at %lu queued bytes",(unsigned long)self->_pendingBytes);}}if(!self->_drainScheduled){self->_drainScheduled=YES;schedule=YES;}}
                if(schedule)dispatch_async(self->_parseQueue,^{[self drainPendingData];});
                if(reachedEOF||readError){if(readError)TLog(@"pty read failed after buffered output: %s",strerror(readError));[self stopShellTerminating:NO];}
            } else if(reachedEOF){TLog(@"shell pty reached EOF");[self stopShellTerminating:NO];}
            else if(readError){TLog(@"pty read failed: %s",strerror(readError));[self stopShellTerminating:YES];}
            free(buffer);
        }
    });
    int ownedMaster=_master;
    dispatch_source_set_cancel_handler(source, ^{close(ownedMaster);});
    if(_presentationReady){_readSourceStarted=YES;dispatch_resume(source);}
    _hiddenPathDesired=[self.config isPluginEnabled:@"hidden-path"];_hiddenPathApplied=_hiddenPathDesired?1:0;
    return YES;
}
- (void)stopShellTerminating:(BOOL)terminate {[self disableSecureKeyboardInput];dispatch_source_t source=nil;int master=-1;pid_t child=-1;@synchronized(_ioLock){source=_readSource;_readSource=nil;if(source&&!_readSourceStarted){_readSourceStarted=YES;dispatch_resume(source);}else if(source&&_readPaused){_readPaused=NO;dispatch_resume(source);}if(terminate){[_pendingChunks removeAllObjects];_pendingHead=0;_pendingBytes=0;_drainScheduled=NO;_backpressureReported=NO;}master=_master;_master=-1;child=_pid;_pid=-1;}if(source)dispatch_source_cancel(source);else if(master>=0)close(master);if(child>0){if(terminate)kill(child,SIGHUP);dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{int status=0;while(waitpid(child,&status,0)<0&&errno==EINTR){}});}}
- (void)drainPendingData {
    for(;;)@autoreleasepool{
        NSData *chunk=nil;dispatch_source_t resumeSource=nil;
        @synchronized(_ioLock){
            if(_pendingHead<_pendingChunks.count){
                chunk=_pendingChunks[_pendingHead];
                _pendingChunks[_pendingHead++]=NSData.data;
                _pendingBytes-=MIN(_pendingBytes,chunk.length);
                if(_pendingHead==_pendingChunks.count||(_pendingHead>=64&&_pendingHead*2>=_pendingChunks.count)){
                    [_pendingChunks removeObjectsInRange:NSMakeRange(0,_pendingHead)];
                    _pendingHead=0;
                }
            }
            if(_readPaused&&_pendingBytes<=1048576&&_pendingChunks.count-_pendingHead<=256&&_readSource){_readPaused=NO;resumeSource=_readSource;}
            if(!chunk)_drainScheduled=NO;
        }
        if(resumeSource)dispatch_resume(resumeSource);
        if(!chunk){
            if(_profileIO)@synchronized(_ioLock){
                fprintf(stderr,"profile bytes=%llu reads=%llu chunks=%llu peak_queue=%llu lock_ms=%.3f decode_ms=%.3f\n",
                        _profileBytes,_profileReads,_profileChunks,_profileQueueHigh,_profileLockSeconds*1000,_profileDecodeSeconds*1000);
            }
            return;
        }
        if(chunk.length)[self consumeData:chunk];
    }
}
- (void)sendBytes:(const void *)bytes length:(NSUInteger)length {
    if(!length)return;if(_diagnosticInput){[_diagnosticInput appendBytes:bytes length:length];return;}if(!_writeQueue)_writeQueue=dispatch_queue_create("com.termatica.pty-write",DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL);NSData *payload=[NSData dataWithBytes:bytes length:length];__weak typeof(self) weakSelf=self;
    dispatch_async(_writeQueue,^{__strong typeof(weakSelf) self=weakSelf;if(!self)return;const uint8_t *cursor=payload.bytes;NSUInteger remaining=payload.length;while(remaining){int master=-1;@synchronized(self->_ioLock){master=self->_master;}if(master<0){TLog(@"input dropped because PTY is closed");return;}ssize_t written=write(master,cursor,remaining);if(written>0){cursor+=written;remaining-=(NSUInteger)written;continue;}if(written<0&&(errno==EAGAIN||errno==EWOULDBLOCK)){struct pollfd descriptor={.fd=master,.events=POLLOUT};if(poll(&descriptor,1,20)>=0)continue;}if(written<0&&errno==EINTR)continue;TLog(@"PTY input write failed: %s",strerror(errno));return;}});
}
- (void)startDiagnosticInputCapture {_diagnosticInput=[NSMutableData data];}
- (NSData *)finishDiagnosticInputCapture {NSData *captured=[_diagnosticInput copy]?:NSData.data;_diagnosticInput=nil;return captured;}
- (void)sendString:(NSString *)string {
    NSData *data = [string dataUsingEncoding:NSUTF8StringEncoding];
    [self sendBytes:data.bytes length:data.length];
}
- (void)applyHiddenPathGeneration:(NSUInteger)generation attempt:(NSUInteger)attempt {
    if(generation!=_hiddenPathGeneration||_master<0||_pid<=0)return;
    pid_t foreground=tcgetpgrp(_master);
    if(foreground!=_pid&&attempt<600){__weak typeof(self) weakSelf=self;dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[weakSelf applyHiddenPathGeneration:generation attempt:attempt+1];});return;}
    NSInteger desired=_hiddenPathDesired?1:0;if(_hiddenPathApplied==desired)return;
    NSString *path=[[[TConfigDirectoryPath() stringByAppendingPathComponent:@"extensions"] stringByAppendingPathComponent:@"hidden-path"] stringByAppendingPathComponent:@"prompt.sh"];
    if(![NSFileManager.defaultManager fileExistsAtPath:path]){if(!desired)_hiddenPathApplied=0;return;}
    NSString *command=[NSString stringWithFormat:@" . \"$TERM_HP\" %@; printf '\\033[2J\\033[H'\r",desired?@"on":@"off"];
    [self sendString:command];
    _hiddenPathApplied=desired;TLog(@"hidden path prompt %@",desired?@"enabled":@"disabled");
}
- (void)setHiddenPathEnabled:(BOOL)enabled {
    _hiddenPathDesired=enabled;NSUInteger generation=++_hiddenPathGeneration;
    if(_hiddenPathApplied==(enabled?1:0))return;
    [self applyHiddenPathGeneration:generation attempt:0];
}
- (void)consumeData:(NSData *)data {
    [self consumeBytes:data.bytes length:data.length];
}
- (void)consumeBytes:(const uint8_t *)bytes length:(NSUInteger)length {
    double waiting=_profileIO?CACurrentMediaTime():0;
    @synchronized(self) {
    double started=_profileIO?CACurrentMediaTime():0;
    static BOOL reportedFirstShellOutput = NO;
    if (!reportedFirstShellOutput) {
        reportedFirstShellOutput = YES;
        TLog(@"first shell output after %.2f ms", (CFAbsoluteTimeGetCurrent() - TProcessStartedAt) * 1000.0);
    }
    BOOL followOutput=_historyOffset==0;NSUInteger historyGeneration=_historyGeneration,oldCursorX=_cursorX,oldCursorY=_cursorY;TDecodeContext decodeContext={.terminal=(__bridge void *)self};
    TDecoderSink sink={.context=&decodeContext,.ascii=TTerminalASCII,.codepoint=TTerminalCodepoint,.codepoints=TTerminalCodepoints,.control=TTerminalControl,.escape=TTerminalEscape,.csi=TTerminalCSI,.string=TTerminalString};
    TDecoderConsume(&_decoder,bytes,length,&sink);
    if(_profileIO){
        _profileLockSeconds+=started-waiting;
        _profileDecodeSeconds+=CACurrentMediaTime()-started;
    }
    if(followOutput)_historyOffset=0;
    else _historyOffset=MIN((NSInteger)_historyCount,_historyOffset+(NSInteger)(_historyGeneration-historyGeneration));
    if(!decodeContext.visible)return;
    _renderGeneration++;
    [self markDamageX:oldCursorX y:oldCursorY width:1 height:1];[self markDamageX:_cursorX y:_cursorY width:1 height:1];
    [self refreshTextView];
    }
}
- (void)putASCIIBytes:(const uint8_t *)bytes length:(NSUInteger)length __attribute__((objc_direct)) {
    NSUInteger offset=0;
    if(_charsetDesignation&&length){BOOL special=bytes[0]=='0';if(_charsetDesignation=='(')_g0SpecialGraphics=special;else _g1SpecialGraphics=special;_charsetDesignation=0;offset=1;if(offset==length)return;}
    if((_activeG1?_g1SpecialGraphics:_g0SpecialGraphics)){for(;offset<length;offset++)[self putCodepoint:TDECSpecialGraphics(bytes[offset])];return;}
    BOOL tracksLinks=_cachedOscIntegration&&(_currentLink.length||_linksByCell.count);NSUInteger startX=_cursorX,startY=_cursorY;
    while(offset<length){
        if(_cursorX>=_cols){if(_autoWrap){_cursorX=0;[self lineFeed];}else{_cursorX=_cols-1;offset=length-1;}}
        TCell *row=[self cellsForRow:_cursorY];
        NSUInteger take=MIN(length-offset,_cols-_cursorX),base=_cursorX;
        for(NSUInteger i=0;i<take;i++){
            NSUInteger x=base+i;uint8_t previousFlags=row[x].flags;if(previousFlags&(TWide|TContinuation))[self clearWideCellAtX:x row:row];
            row[x]=(TCell){.ch=bytes[offset+i],.fg=_currentFG,.bg=_currentBG,.flags=_currentFlags};
            if(_underlineStyles&&(_currentUnderlineStyle||(previousFlags&TUnderline)))_underlineStyles[[self physicalRowForRow:_cursorY]*_cols+x]=_currentUnderlineStyle;
            if(tracksLinks){NSNumber *key=[self linkKeyForX:x y:_cursorY];if(_currentLink.length)_linksByCell[key]=_currentLink;else[_linksByCell removeObjectForKey:key];}
        }
        _cursorX+=take;offset+=take;
    }
    if(length){
        _lastEmittedCodepoint=bytes[length-1];_hasLastEmittedCodepoint=YES;
        NSUInteger endY=_cursorY,endX=_cursorX;
        if(endY==startY){[self markDamageX:startX y:startY width:MAX(1,endX-startX) height:1];}
        else{[self markDamageX:startX y:startY width:_cols-startX height:1];if(endY>startY+1)[self markDamageX:0 y:startY+1 width:_cols height:(endY-(startY+1))];[self markDamageX:0 y:endY width:endX height:1];}
    }
}
- (void)handleControl:(uint8_t)control __attribute__((objc_direct)) {
    if(control==7){dispatch_async(dispatch_get_main_queue(),^{NSString *bell=self.config.bellStyle?:@"sound";if([bell containsString:@"sound"])NSBeep();if([bell containsString:@"visual"]){CABasicAnimation *flash=[CABasicAnimation animationWithKeyPath:@"opacity"];flash.fromValue=@0.3;flash.toValue=@1;flash.duration=0.15;[self.layer addAnimation:flash forKey:@"termatica.bell"];}});return;}
    if(control==8){if(_cursorX)_cursorX--;return;}
    if(control==9){_cursorX=MIN(((_cursorX/8)+1)*8,_cols-1);return;}
    if(control==14){_activeG1=YES;return;}
    if(control==15){_activeG1=NO;return;}
    if(control==10||control==11||control==12){[self lineFeed];return;}
    if(control==13)_cursorX=0;
}
- (void)handleEscape:(uint8_t)finalByte __attribute__((objc_direct)) {
    if(finalByte=='('||finalByte==')'){_charsetDesignation=finalByte;}
    else if(finalByte=='7'){_savedX=_cursorX;_savedY=_cursorY;}
    else if(finalByte=='8'){_cursorX=MIN(_savedX,_cols-1);_cursorY=MIN(_savedY,_rows-1);}
    else if(finalByte=='D')[self lineFeed];
    else if(finalByte=='E'){_cursorX=0;[self lineFeed];}
    else if(finalByte=='M')[self reverseIndex];
    else if(finalByte=='c')[self resetTerminal];
}
static int TCSIParameter(const int *parameters,NSUInteger count,NSUInteger index,int defaultValue){return index<count&&parameters[index]?parameters[index]:defaultValue;}
- (int)privateModeStatus:(int)mode {BOOL known=YES,enabled=NO;if(mode==1)enabled=_applicationCursorKeys;else if(mode==7)enabled=_autoWrap;else if(mode==9||mode==1000||mode==1002||mode==1003)enabled=_mouseTrackingMode==(NSUInteger)mode;else if(mode==12)enabled=_cursorBlink;else if(mode==25)enabled=_cursorVisible;else if(mode==47||mode==1047||mode==1049)enabled=_alternateScreen;else if(mode==1004)enabled=_focusReporting;else if(mode==1005)enabled=_utf8Mouse;else if(mode==1006)enabled=_sgrMouse;else if(mode==1007)enabled=_alternateScroll;else if(mode==1015)enabled=_urxvtMouse;else if(mode==1016)enabled=_pixelMouse;else if(mode==2004)enabled=_bracketedPaste;else if(mode==2026)enabled=_synchronizedUpdates;else known=NO;return known?(enabled?1:2):0;}
- (void)executeCSI:(uint8_t)command prefix:(uint8_t)prefix intermediate:(uint8_t)intermediate parameters:(const int *)parameters count:(NSUInteger)count __attribute__((objc_direct)) {
    int n=TCSIParameter(parameters,count,0,1);
    if(intermediate==' '&&command=='q'){int style=parameters[0];_applicationCursorStyle=(style==3||style==4)?@"underline":((style==5||style==6)?@"bar":@"block");_cursorBlink=style==0||style==1||style==3||style==5;[self startCursorBlink];[self setNeedsDisplay:YES];return;}
    if(intermediate=='$'&&command=='p'){NSString *leader=prefix?[NSString stringWithFormat:@"%c",prefix]:@"";for(NSUInteger i=0;i<count;i++){int mode=parameters[i],status=prefix=='?'?[self privateModeStatus:mode]:0;[self sendString:[NSString stringWithFormat:@"\033[%@%d;%d$y",leader,mode,status]];}return;}
    if((prefix=='>'||prefix=='=')&&command=='u'){
        NSUInteger flags=(NSUInteger)MAX(0,parameters[0])&31,mode=count>1?(NSUInteger)MAX(1,parameters[1]):1;
        if(prefix=='>'){NSMutableArray<NSNumber *> *stack=_alternateScreen?_alternateKittyKeyboardStack:_mainKittyKeyboardStack;if(stack.count>=32)[stack removeObjectAtIndex:0];[stack addObject:@(_kittyKeyboardFlags)];_kittyKeyboardFlags=flags;}
        else if(mode==2)_kittyKeyboardFlags|=flags;else if(mode==3)_kittyKeyboardFlags&=~flags;else _kittyKeyboardFlags=flags;
        if(_alternateScreen)_alternateKittyKeyboardFlags=_kittyKeyboardFlags;else _mainKittyKeyboardFlags=_kittyKeyboardFlags;return;
    }
    if(prefix=='<'&&command=='u'){NSMutableArray<NSNumber *> *stack=_alternateScreen?_alternateKittyKeyboardStack:_mainKittyKeyboardStack;NSUInteger pops=(NSUInteger)MAX(1,parameters[0]);if(pops>stack.count){[stack removeAllObjects];_kittyKeyboardFlags=0;}else while(pops--){_kittyKeyboardFlags=stack.lastObject.unsignedIntegerValue;[stack removeLastObject];}if(_alternateScreen)_alternateKittyKeyboardFlags=_kittyKeyboardFlags;else _mainKittyKeyboardFlags=_kittyKeyboardFlags;return;}
    if(prefix=='?'&&command=='u'){[self sendString:[NSString stringWithFormat:@"\033[?%luu",(unsigned long)_kittyKeyboardFlags]];return;}
    if(prefix=='>'&&command=='m'&&parameters[0]==4){_modifyOtherKeys=(NSUInteger)MAX(0,count>1?parameters[1]:0);return;}
    switch (command) {
        case 'A': _cursorY = n > (int)_cursorY ? 0 : _cursorY - n; break;
        case 'B': _cursorY = MIN(_rows - 1, _cursorY + n); break;
        case 'C': _cursorX = MIN(_cols - 1, _cursorX + n); break;
        case 'D': _cursorX = n > (int)_cursorX ? 0 : _cursorX - n; break;
        case 'E': _cursorY = MIN(_rows - 1, _cursorY + n); _cursorX = 0; break;
        case 'F': _cursorY = n > (int)_cursorY ? 0 : _cursorY - n; _cursorX = 0; break;
        case 'G': _cursorX = MIN(_cols - 1, (NSUInteger)(n - 1)); break;
        case 'H': case 'f': _cursorY = MIN(_rows - 1, (NSUInteger)(TCSIParameter(parameters,count,0,1) - 1)); _cursorX = MIN(_cols - 1, (NSUInteger)(TCSIParameter(parameters,count,1,1) - 1)); break;
        case 'd': _cursorY = MIN(_rows - 1, (NSUInteger)(n - 1)); break;
        case 'J': [self eraseDisplay:parameters[0]]; break;
        case 'K': [self eraseLine:parameters[0]]; break;
        case 'm': [self applySGRParameters:parameters count:count]; break;
        case 's': _savedX = _cursorX; _savedY = _cursorY; break;
        case 'u': _cursorX = MIN(_savedX, _cols-1); _cursorY = MIN(_savedY, _rows-1); break;
        case 'r': {
            NSUInteger top = (NSUInteger)(TCSIParameter(parameters,count,0,1) - 1);
            NSUInteger bottom = (NSUInteger)(TCSIParameter(parameters,count,1,(int)_rows) - 1);
            if (top < bottom && bottom < _rows) { _scrollTop = top; _scrollBottom = bottom; _cursorX = _cursorY = 0;if(_synchronizedUpdates&&!_alternateScreen&&_bracketedPaste&&_focusReporting&&_kittyKeyboardFlags&&(top||bottom+1<_rows)){_inlineViewportMode=YES;if(top==0&&bottom+1<_rows)_inlineViewportTop=bottom+1;} }
            break;
        }
        case 'h': case 'l': if(prefix)for(NSUInteger i=0;i<count;i++)[self setPrivateMode:parameters[i] enabled:command=='h'];break;
        case 'P': [self deleteCharacters:n]; break;
        case '@': [self insertCharacters:n]; break;
        case 'X': [self eraseCharacters:n]; break;
        case 'L': [self insertLines:n]; break;
        case 'M': [self deleteLines:n]; break;
        case 'n': if(parameters[0]==6)[self sendString:[NSString stringWithFormat:@"\033[%lu;%luR",_cursorY+1,_cursorX+1]];else if(parameters[0]==5)[self sendString:@"\033[0n"];break;
        case 't': if(parameters[0]==14)[self sendString:[NSString stringWithFormat:@"\033[4;%lu;%lut",(unsigned long)lrint(self.bounds.size.height),(unsigned long)lrint(self.bounds.size.width)]];else if(parameters[0]==18)[self sendString:[NSString stringWithFormat:@"\033[8;%lu;%lut",(unsigned long)_rows,(unsigned long)_cols]];break;
        case 'b': {
            if(!_hasLastEmittedCodepoint)break;
            if(_lastEmittedCodepoint>=32&&_lastEmittedCodepoint<127){
                uint8_t repeated[256];memset(repeated,(int)_lastEmittedCodepoint,sizeof(repeated));
                for(int remaining=n;remaining>0;remaining-=MIN(remaining,(int)sizeof(repeated)))[self putASCIIBytes:repeated length:(NSUInteger)MIN(remaining,(int)sizeof(repeated))];
            }else{
                uint32_t repeated[128];for(NSUInteger i=0;i<sizeof(repeated)/sizeof(repeated[0]);i++)repeated[i]=_lastEmittedCodepoint;
                for(int remaining=n;remaining>0;remaining-=MIN(remaining,(int)(sizeof(repeated)/sizeof(repeated[0]))))[self putCodepoints:repeated count:(NSUInteger)MIN(remaining,(int)(sizeof(repeated)/sizeof(repeated[0])))];
            }
            break;
        }
        case 'c': {
            if(prefix=='>')[self sendString:@"\033[>0;120;0c"];
            else if(!prefix||prefix=='?')[self sendString:@"\033[?1;2c"];
            break;
        }
        default: break;
    }
}
- (void)applySGRParameters:(const int *)parameters count:(NSUInteger)count {
    if(count==1&&parameters[0]==0){_currentFG=_currentBG=TDefaultColor;_currentFlags=0;_currentUnderlineStyle=0;return;}
    for(NSUInteger i=0;i<count;i++){
        int p=parameters[i];
        if (p == 0) { _currentFG = _currentBG = TDefaultColor; _currentFlags = 0; _currentUnderlineStyle=0; }
        else if (p == 1) _currentFlags |= TBold;
        else if (p == 3) _currentFlags |= TItalic;
        else if (p == 4) { _currentFlags |= TUnderline; _currentUnderlineStyle=1; if(i+1<count&&parameters[i+1]>=0&&parameters[i+1]<=5){_currentUnderlineStyle=(uint8_t)parameters[i+1];i++;} }
        else if (p == 7) _currentFlags |= TInverse;
        else if (p == 22) _currentFlags &= ~TBold;
        else if (p == 23) _currentFlags &= ~TItalic;
        else if (p == 24) { _currentFlags &= ~TUnderline; _currentUnderlineStyle=0; }
        else if (p == 27) _currentFlags &= ~TInverse;
        else if (p >= 30 && p <= 37) _currentFG = _palette256Valid ? _palette256[p - 30] : TRGB(self.config.palette[p - 30]);
        else if (p >= 40 && p <= 47) _currentBG = _palette256Valid ? _palette256[p - 40] : TRGB(self.config.palette[p - 40]);
        else if (p >= 90 && p <= 97) _currentFG = _palette256Valid ? _palette256[p - 90 + 8] : TRGB(self.config.palette[p - 90 + 8]);
        else if (p >= 100 && p <= 107) _currentBG = _palette256Valid ? _palette256[p - 100 + 8] : TRGB(self.config.palette[p - 100 + 8]);
        else if (p == 39) _currentFG = TDefaultColor;
        else if (p == 49) _currentBG = TDefaultColor;
        else if((p==38||p==48)&&i+1<count){
            uint32_t color = TDefaultColor;
            if(parameters[i+1]==5&&i+2<count){color=[self colorFor256:parameters[i+2]];i+=2;}
            else if(parameters[i+1]==2&&i+4<count){NSUInteger first=(i+5<count&&parameters[i+2]==0)?i+3:i+2;color=((parameters[first]&255)<<16)|((parameters[first+1]&255)<<8)|(parameters[first+2]&255);i=first+2;}
            if (p == 38) _currentFG = color; else _currentBG = color;
        }
    }
}
- (uint32_t)colorFor256:(int)i __attribute__((objc_direct)) {
    if (i < 16) return TRGB(self.config.palette[MAX(0, i)]);
    if (i < 232) { int q=i-16, r=q/36, g=(q/6)%6, b=q%6; int levels[]={0,95,135,175,215,255}; return (levels[r]<<16)|(levels[g]<<8)|levels[b]; }
    int v = 8 + (i - 232) * 10; return (v<<16)|(v<<8)|v;
}
- (void)enterAlternateScreen {
    if(_alternateScreen)return;_hasSelection=NO;_selecting=NO;_mainKittyKeyboardFlags=_kittyKeyboardFlags;_kittyKeyboardFlags=_alternateKittyKeyboardFlags;_inlineViewportMode=NO;_inlineViewportTop=0;[self normalizeRows];_primaryScreen=[NSData dataWithBytes:_cells length:_cols*_rows*sizeof(TCell)];_primaryUnderlineStyles=_underlineStyles?[NSData dataWithBytes:_underlineStyles length:_cols*_rows]:nil;_primaryInlineImages=[_inlineImages copy];_primaryKittyImageIDs=[_kittyImageIDs copy];_inlineImages=[NSMutableDictionary dictionary];_kittyImageIDs=[NSMutableDictionary dictionary];_primaryCols=_cols;_primaryRows=_rows;_primaryCursorX=_cursorX;_primaryCursorY=_cursorY;_alternateScreen=YES;_historyOffset=0;[self eraseDisplay:2];_cursorX=_cursorY=0;[self markAllDamage];
}
- (void)leaveAlternateScreen {
    if(!_alternateScreen)return;_hasSelection=NO;_selecting=NO;_alternateKittyKeyboardFlags=_kittyKeyboardFlags;_kittyKeyboardFlags=_mainKittyKeyboardFlags;TCell blank=[self blankCell];for(NSUInteger i=0;i<_cols*_rows;i++)_cells[i]=blank;if(_underlineStyles)memset(_underlineStyles,0,_cols*_rows);NSUInteger copyRows=MIN(_rows,_primaryRows),copyCols=MIN(_cols,_primaryCols);const TCell *saved=_primaryScreen.bytes;const uint8_t *savedUnderlines=_primaryUnderlineStyles.bytes;for(NSUInteger y=0;y<copyRows;y++){memcpy(_cells+y*_cols,saved+y*_primaryCols,copyCols*sizeof(TCell));if(_underlineStyles&&savedUnderlines)memcpy(_underlineStyles+y*_cols,savedUnderlines+y*_primaryCols,copyCols);}_cursorX=MIN(_primaryCursorX,_cols-1);_cursorY=MIN(_primaryCursorY,_rows-1);_inlineImages=[_primaryInlineImages mutableCopy]?:[NSMutableDictionary dictionary];_kittyImageIDs=[_primaryKittyImageIDs mutableCopy]?:[NSMutableDictionary dictionary];_primaryScreen=nil;_primaryUnderlineStyles=nil;_primaryInlineImages=nil;_primaryKittyImageIDs=nil;_alternateScreen=NO;_historyOffset=0;[self markAllDamage];
}
- (void)setPrivateMode:(int)mode enabled:(BOOL)enabled {
    if (mode == 25) _cursorVisible = enabled;
    else if (mode == 2004) {_bracketedPaste = enabled;if(!enabled){_inlineViewportMode=NO;_inlineViewportTop=0;}}
    else if (mode == 1049 || mode == 47 || mode == 1047) {if(enabled)[self enterAlternateScreen];else[self leaveAlternateScreen];}
    else if(mode==1)_applicationCursorKeys=enabled;
    else if(mode==7)_autoWrap=enabled;
    else if(mode==1004)_focusReporting=enabled;
    else if(mode==1007)_alternateScroll=enabled;
    else if(mode==9||mode==1000||mode==1002||mode==1003){_mouseTrackingMode=enabled?(NSUInteger)mode:0;_applicationMouseButtonDown=NO;_hasLastMouseMotion=NO;}
    else if(mode==1005)_utf8Mouse=enabled;
    else if(mode==1006)_sgrMouse=enabled;
    else if(mode==1015)_urxvtMouse=enabled;
    else if(mode==1016)_pixelMouse=enabled;
    else if(mode==2026){_synchronizedUpdates=enabled;if(enabled&&!_alternateScreen&&_bracketedPaste&&_focusReporting&&_kittyKeyboardFlags)_inlineViewportMode=YES;}
    else if(mode==12){_cursorBlink=enabled;[self startCursorBlink];}
}
- (uint32_t)internGrapheme:(NSString *)value {
    NSNumber *existing=_graphemeIDs[value];if(existing)return existing.unsignedIntValue;
    if(_graphemes.count>=0xEEFFFF)return 0xFFFD;uint32_t token=(uint32_t)(TClusterBase+_graphemes.count);[_graphemes addObject:value];_graphemeIDs[value]=@(token);return token;
}
- (NSNumber *)linkKeyForX:(NSUInteger)x y:(NSUInteger)y {return @(([self physicalRowForRow:y]*_cols)+x);}
- (void)clearWideCellAtX:(NSUInteger)x row:(TCell *)row __attribute__((objc_direct)) {
    if(!row||x>=_cols)return;
    NSUInteger first=x,last=x;
    if(row[x].flags&TWide){last=MIN(_cols-1,x+1);}
    else if(row[x].flags&TContinuation){first=x?x-1:x;}
    else return;
    TCell blank=[self blankCell];NSUInteger physical=[self physicalRowForRow:_cursorY];
    for(NSUInteger column=first;column<=last;column++){
        row[column]=blank;
        if(_underlineStyles)_underlineStyles[physical*_cols+column]=0;
        if(_linksByCell.count)[_linksByCell removeObjectForKey:@(physical*_cols+column)];
    }
    [self markDamageX:first y:_cursorY width:last-first+1 height:1];
}
- (void)sanitizeWideCellsInRow:(TCell *)row logicalRow:(NSUInteger)logicalRow __attribute__((objc_direct)) {
    if(!row||logicalRow>=_rows)return;NSUInteger physical=[self physicalRowForRow:logicalRow];TCell blank=[self blankCell];
    for(NSUInteger x=0;x<_cols;x++){
        if(row[x].flags&TWide){if(x+1<_cols&&(row[x+1].flags&TContinuation)){x++;continue;}}
        else if(!(row[x].flags&TContinuation))continue;
        row[x]=blank;if(_underlineStyles)_underlineStyles[physical*_cols+x]=0;if(_linksByCell.count)[_linksByCell removeObjectForKey:@(physical*_cols+x)];[self markDamageX:x y:logicalRow width:1 height:1];
    }
}
- (void)sanitizeWideCellsInRow:(TCell *)row __attribute__((objc_direct)) {[self sanitizeWideCellsInRow:row logicalRow:_cursorY];}
static inline BOOL TMayJoinGrapheme(uint32_t codepoint,uint32_t previous,uint8_t previousFlags) {
    if(previousFlags&TCluster)return YES;
    if(TUnicodeRegional(previous)||previous==0x200D)return YES;
    if(codepoint==0xFE0F||codepoint==0x200D||TUnicodeRegional(codepoint))return YES;
    if(codepoint>=0x300&&codepoint<=0x36F)return YES;
    if(codepoint<0x483||(codepoint>=0x1F000&&codepoint<0x1F3FB)||(codepoint>0x1F3FF&&codepoint<0xE0020))return NO;
    if(TUnicodeCombining(codepoint))return YES;
    BOOL jamo=(codepoint>=0x1100&&codepoint<=0x11FF)||(codepoint>=0xA960&&codepoint<=0xA97F)||(codepoint>=0xD7B0&&codepoint<=0xD7FF);
    BOOL previousJamo=(previous>=0x1100&&previous<=0x11FF)||(previous>=0xA960&&previous<=0xA97F)||(previous>=0xD7B0&&previous<=0xD7FF);
    return jamo&&previousJamo;
}
static inline NSUInteger TCachedUnicodeWidth(uint32_t cp,uint32_t *keys,uint8_t *values){
    NSUInteger index=(NSUInteger)((cp^(cp>>8))&255);if(keys[index]==cp)return values[index];NSUInteger width=TUnicodeWide(cp)?2:1;keys[index]=cp;values[index]=(uint8_t)width;return width;
}
- (void)putCodepoints:(const uint32_t *)codepoints count:(NSUInteger)count __attribute__((objc_direct)) {
    BOOL tracksLinks=_cachedOscIntegration&&(_currentLink.length||_linksByCell.count);
    NSUInteger startX=_cursorX,startY=_cursorY;
    for(NSUInteger i=0;i<count;i++){
        uint32_t cp=codepoints[i];
        BOOL commonCJK=cp>=0x2E80&&cp<=0xA4CF&&cp!=0x303F;
        BOOL ordinaryNarrow=cp<0x300||(cp>=0x370&&cp<0x483);
        if(_cachedUnicodeRendering&&!commonCJK&&!ordinaryNarrow&&_cursorX){
            TCell *row=[self cellsForRow:_cursorY];NSUInteger baseX=_cursorX-1;if((row[baseX].flags&TContinuation)&&baseX)baseX--;
            uint32_t previous=row[baseX].ch;uint8_t previousFlags=row[baseX].flags;
            if(TMayJoinGrapheme(cp,previous,previousFlags)){[self putCodepoint:cp];continue;}
        }
        NSUInteger width=_cachedUnicodeRendering?(commonCJK?2:(ordinaryNarrow?1:TCachedUnicodeWidth(cp,_unicodeWidthKeys,_unicodeWidthValues))):1;
        if(_cursorX>=_cols||_cursorX+width>_cols){
            if(_autoWrap){
                _cursorX=0;
                if(_alternateScreen&&_cursorY==_scrollBottom&&_scrollTop==0&&_scrollBottom==_rows-1){
                    _hasSelection=NO;_selecting=NO;
                    _damageValid=_damageFull=YES;_damageMinX=_damageMinY=0;_damageMaxX=_cols;_damageMaxY=_rows;
                    NSUInteger physical=[self rotateRowsUpFrom:0 to:_rows-1];[self clearPhysicalRow:physical];
                }else [self lineFeed];
            }else _cursorX=_cols-width;
        }
        TCell *row=[self cellsForRow:_cursorY];uint8_t previousFlags=row[_cursorX].flags;
        if(previousFlags&(TWide|TContinuation))[self clearWideCellAtX:_cursorX row:row];
        if(width==2&&(row[_cursorX+1].flags&TWide))[self clearWideCellAtX:_cursorX+1 row:row];
        row[_cursorX]=(TCell){.ch=cp,.fg=_currentFG,.bg=_currentBG,.flags=_currentFlags|(width==2?TWide:0)};
        if(_underlineStyles&&(_currentUnderlineStyle||(previousFlags&TUnderline)))_underlineStyles[[self physicalRowForRow:_cursorY]*_cols+_cursorX]=_currentUnderlineStyle;
        if(tracksLinks){NSNumber *key=[self linkKeyForX:_cursorX y:_cursorY];if(_currentLink.length)_linksByCell[key]=_currentLink;else[_linksByCell removeObjectForKey:key];}
        if(width==2){row[_cursorX+1]=(TCell){.ch=0,.fg=_currentFG,.bg=_currentBG,.flags=TContinuation};if(tracksLinks){NSNumber *key=[self linkKeyForX:_cursorX+1 y:_cursorY];if(_currentLink.length)_linksByCell[key]=_currentLink;else[_linksByCell removeObjectForKey:key];}}
        _cursorX+=width;
    }
    if(count){
        _lastEmittedCodepoint=codepoints[count-1];_hasLastEmittedCodepoint=YES;
        NSUInteger endY=_cursorY,endX=_cursorX;
        if(endY==startY)[self markDamageX:startX y:startY width:MAX(1,endX-startX) height:1];
        else{[self markDamageX:startX y:startY width:_cols-startX height:1];if(endY>startY+1)[self markDamageX:0 y:startY+1 width:_cols height:endY-startY-1];[self markDamageX:0 y:endY width:MAX(1,endX) height:1];}
    }
}
- (void)putCodepoint:(uint32_t)cp __attribute__((objc_direct)) {
    if(_cachedUnicodeRendering&&_cursorX){
        TCell *row=[self cellsForRow:_cursorY];NSUInteger baseX=_cursorX-1;if((row[baseX].flags&TContinuation)&&baseX)baseX--;TCell *base=&row[baseX];
        if(TMayJoinGrapheme(cp,base->ch,base->flags)){
            uint64_t pairKey=((uint64_t)base->ch<<32)|cp;NSUInteger pairIndex=(NSUInteger)((pairKey^(pairKey>>29))&255);uint32_t cachedToken=_graphemePairKeys[pairIndex]==pairKey?_graphemePairValues[pairIndex]:0;
            BOOL joins=cachedToken!=0;
            NSString *candidate=nil;
            if(!joins){
                NSString *existing=[self stringForCodepoint:base->ch],*scalar=[self stringForCodepoint:cp];candidate=[existing stringByAppendingString:scalar];
                NSRange composed=[candidate rangeOfComposedCharacterSequenceAtIndex:0];joins=composed.location==0&&NSMaxRange(composed)==candidate.length;
            }
            if(joins&&base->ch!=' '&&!(base->flags&TContinuation)){
                uint32_t token=cachedToken;
                if(!token){if(!candidate){NSString *existing=[self stringForCodepoint:base->ch],*scalar=[self stringForCodepoint:cp];candidate=[existing stringByAppendingString:scalar];}token=[self internGrapheme:candidate];_graphemePairKeys[pairIndex]=pairKey;_graphemePairValues[pairIndex]=token;}
                base->ch=token;base->flags|=TCluster;
                if((TUnicodeWide(cp)||cp==0xFE0F||cp==0x200D)&&!(base->flags&TWide)&&baseX+1<_cols){NSUInteger continuationX=baseX+1;[self clearWideCellAtX:continuationX row:row];base->flags|=TWide;row[continuationX]=(TCell){.ch=0,.fg=base->fg,.bg=base->bg,.flags=TContinuation};NSUInteger physical=[self physicalRowForRow:_cursorY];if(_underlineStyles)_underlineStyles[physical*_cols+continuationX]=_underlineStyles[physical*_cols+baseX];NSNumber *baseLink=[self linkKeyForX:baseX y:_cursorY],*continuationLink=[self linkKeyForX:continuationX y:_cursorY];NSString *link=_linksByCell[baseLink];if(link)_linksByCell[continuationLink]=link;else[_linksByCell removeObjectForKey:continuationLink];if(_cursorX==continuationX)_cursorX++;}
                _lastEmittedCodepoint=cp;_hasLastEmittedCodepoint=YES;[self markDamageX:baseX y:_cursorY width:(base->flags&TWide)?2:1 height:1];return;
            }
        }
    }
    NSUInteger width=_cachedUnicodeRendering?TCachedUnicodeWidth(cp,_unicodeWidthKeys,_unicodeWidthValues):1;
    if (_cursorX >= _cols||(_cursorX+width>_cols)) {if(_autoWrap){_cursorX = 0; [self lineFeed];}else _cursorX=_cols-width;}
    TCell *row=[self cellsForRow:_cursorY];[self clearWideCellAtX:_cursorX row:row];TCell *c=row+_cursorX;
    c->ch = cp; c->fg = _currentFG; c->bg = _currentBG; c->flags = _currentFlags|(width==2?TWide:0);
    [self markDamageX:_cursorX y:_cursorY width:width height:1];
    BOOL tracksLinks=_cachedOscIntegration&&(_currentLink.length||_linksByCell.count);
    if(tracksLinks){NSNumber *linkKey=[self linkKeyForX:_cursorX y:_cursorY];if(_currentLink.length)_linksByCell[linkKey]=_currentLink;else[_linksByCell removeObjectForKey:linkKey];}
    if(width==2){row[_cursorX+1]=(TCell){.ch=0,.fg=_currentFG,.bg=_currentBG,.flags=TContinuation};if(tracksLinks){NSNumber *continuation=[self linkKeyForX:_cursorX+1 y:_cursorY];if(_currentLink.length)_linksByCell[continuation]=_currentLink;else[_linksByCell removeObjectForKey:continuation];}}
    _cursorX+=width;_lastEmittedCodepoint=cp;_hasLastEmittedCodepoint=YES;
}
- (void)lineFeed __attribute__((objc_direct)) {
    // Writing the final cell leaves an implicit pending wrap at columns.  A
    // real line-feed consumes that pending wrap; keeping it would line-feed a
    // second time when the next printable character arrives.
    if(_cursorX>=_cols&&_cols)_cursorX=_cols-1;
    if (_cursorY == _scrollBottom) [self scrollUp];
    else _cursorY = MIN(_rows - 1, _cursorY + 1);
}
- (void)scrollUp __attribute__((objc_direct)) {
    if(_alternateScreen&&_scrollTop==0&&_scrollBottom==_rows-1){
        _hasSelection=NO;_selecting=NO;
        _damageValid=_damageFull=YES;_damageMinX=_damageMinY=0;_damageMaxX=_cols;_damageMaxY=_rows;
        NSUInteger physical=[self rotateRowsUpFrom:0 to:_rows-1];[self clearPhysicalRow:physical];
        return;
    }
    [self markDamageX:0 y:_scrollTop width:_cols height:_scrollBottom-_scrollTop+1];
    if(_alternateScreen||_scrollTop>0){_hasSelection=NO;_selecting=NO;}
    if(!_alternateScreen&&_scrollTop==0){
        TCell *top=[self cellsForRow:0];NSUInteger used=_cols;TCell blank=[self blankCell];while(used){TCell cell=top[used-1];if(cell.ch!=blank.ch||cell.flags!=blank.flags||cell.fg!=blank.fg||cell.bg!=blank.bg)break;used--;}
        [self addHistoryCells:top count:MAX((NSUInteger)1,used)];
    }
    if (_scrollTop == 0 && _scrollBottom == _rows - 1) {
        NSUInteger physical=[self rotateRowsUpFrom:0 to:_rows-1];[self clearPhysicalRow:physical];return;
    }
    NSUInteger physical=[self rotateRowsUpFrom:_scrollTop to:_scrollBottom];[self clearPhysicalRow:physical];
}
- (void)reverseIndex {
    _hasSelection=NO;_selecting=NO;
    [self markDamageX:0 y:_scrollTop width:_cols height:_scrollBottom-_scrollTop+1];
    if (_cursorY > _scrollTop) { _cursorY--; return; }
    NSUInteger physical=[self rotateRowsDownFrom:_scrollTop to:_scrollBottom];[self clearPhysicalRow:physical];
}
- (void)clearLinksInRow:(NSUInteger)y from:(NSUInteger)start to:(NSUInteger)end {if(!_linksByCell.count||y>=_rows)return;for(NSUInteger x=start;x<MIN(end,_cols);x++)[_linksByCell removeObjectForKey:[self linkKeyForX:x y:y]];}
- (void)eraseDisplay:(int)mode {
    TCell blank=[self blankCell];
    if (mode==2 || mode==3) { for(NSUInteger i=0;i<_cols*_rows;i++) _cells[i]=blank;if(_underlineStyles)memset(_underlineStyles,0,_cols*_rows);[_linksByCell removeAllObjects];[self resetRowOrder];if(mode==3)[self clearHistory];[self markAllDamage]; }
    else if(mode==0){for(NSUInteger y=_cursorY;y<_rows;y++){TCell *row=[self cellsForRow:y];NSUInteger start=y==_cursorY?_cursorX:0,physical=[self physicalRowForRow:y];for(NSUInteger x=start;x<_cols;x++)row[x]=blank;if(_underlineStyles)memset(_underlineStyles+physical*_cols+start,0,_cols-start);[self clearLinksInRow:y from:start to:_cols];}[self markDamageX:0 y:_cursorY width:_cols height:_rows-_cursorY];}
    else if(mode==1){for(NSUInteger y=0;y<=_cursorY&&y<_rows;y++){TCell *row=[self cellsForRow:y];NSUInteger end=y==_cursorY?MIN(_cols,_cursorX+1):_cols,physical=[self physicalRowForRow:y];for(NSUInteger x=0;x<end;x++)row[x]=blank;if(_underlineStyles)memset(_underlineStyles+physical*_cols,0,end);[self clearLinksInRow:y from:0 to:end];}[self markDamageX:0 y:0 width:_cols height:MIN(_rows,_cursorY+1)];}
}
- (void)eraseLine:(int)mode {
    TCell blank=[self blankCell]; NSUInteger a=0,b=_cols;
    if(mode==0)a=_cursorX; else if(mode==1)b=MIN(_cols,_cursorX+1);
    TCell *row=[self cellsForRow:_cursorY];for(NSUInteger x=a;x<b;x++)row[x]=blank;[self sanitizeWideCellsInRow:row];if(_underlineStyles)memset(_underlineStyles+[self physicalRowForRow:_cursorY]*_cols+a,0,b-a);[self clearLinksInRow:_cursorY from:a to:b];[self markDamageX:a y:_cursorY width:b-a height:1];
}
- (void)eraseCharacters:(int)n { TCell b=[self blankCell],*row=[self cellsForRow:_cursorY];NSUInteger end=MIN(_cols,_cursorX+(NSUInteger)n);for(NSUInteger x=_cursorX;x<end;x++)row[x]=b;[self sanitizeWideCellsInRow:row];if(_underlineStyles)memset(_underlineStyles+[self physicalRowForRow:_cursorY]*_cols+_cursorX,0,end-_cursorX);[self clearLinksInRow:_cursorY from:_cursorX to:end];[self markDamageX:_cursorX y:_cursorY width:end-_cursorX height:1]; }
- (void)deleteCharacters:(int)n { NSUInteger count=MIN((NSUInteger)n,_cols-_cursorX);TCell b=[self blankCell],*row=[self cellsForRow:_cursorY];memmove(row+_cursorX,row+_cursorX+count,(_cols-_cursorX-count)*sizeof(TCell));for(NSUInteger x=_cols-count;x<_cols;x++)row[x]=b;[self sanitizeWideCellsInRow:row];if(_underlineStyles){uint8_t *styles=_underlineStyles+[self physicalRowForRow:_cursorY]*_cols;memmove(styles+_cursorX,styles+_cursorX+count,_cols-_cursorX-count);memset(styles+_cols-count,0,count);}[self clearLinksInRow:_cursorY from:_cursorX to:_cols];[self markDamageX:_cursorX y:_cursorY width:_cols-_cursorX height:1]; }
- (void)insertCharacters:(int)n { NSUInteger count=MIN((NSUInteger)n,_cols-_cursorX);TCell b=[self blankCell],*row=[self cellsForRow:_cursorY];memmove(row+_cursorX+count,row+_cursorX,(_cols-_cursorX-count)*sizeof(TCell));for(NSUInteger x=_cursorX;x<_cursorX+count;x++)row[x]=b;[self sanitizeWideCellsInRow:row];if(_underlineStyles){uint8_t *styles=_underlineStyles+[self physicalRowForRow:_cursorY]*_cols;memmove(styles+_cursorX+count,styles+_cursorX,_cols-_cursorX-count);memset(styles+_cursorX,0,count);}[self clearLinksInRow:_cursorY from:_cursorX to:_cols];[self markDamageX:_cursorX y:_cursorY width:_cols-_cursorX height:1]; }
- (void)insertLines:(int)n { if(_cursorY<_scrollTop||_cursorY>_scrollBottom)return;_hasSelection=NO;_selecting=NO;[self normalizeRows];NSUInteger count=MIN((NSUInteger)n,_scrollBottom-_cursorY+1);memmove(_cells+(_cursorY+count)*_cols,_cells+_cursorY*_cols,(_scrollBottom-_cursorY+1-count)*_cols*sizeof(TCell));if(_underlineStyles){memmove(_underlineStyles+(_cursorY+count)*_cols,_underlineStyles+_cursorY*_cols,(_scrollBottom-_cursorY+1-count)*_cols);memset(_underlineStyles+_cursorY*_cols,0,count*_cols);}TCell b=[self blankCell];for(NSUInteger i=_cursorY*_cols;i<(_cursorY+count)*_cols;i++)_cells[i]=b;[_linksByCell removeAllObjects];[self markDamageX:0 y:_cursorY width:_cols height:_scrollBottom-_cursorY+1]; }
- (void)deleteLines:(int)n { if(_cursorY<_scrollTop||_cursorY>_scrollBottom)return;_hasSelection=NO;_selecting=NO;[self normalizeRows];NSUInteger count=MIN((NSUInteger)n,_scrollBottom-_cursorY+1);memmove(_cells+_cursorY*_cols,_cells+(_cursorY+count)*_cols,(_scrollBottom-_cursorY+1-count)*_cols*sizeof(TCell));if(_underlineStyles){memmove(_underlineStyles+_cursorY*_cols,_underlineStyles+(_cursorY+count)*_cols,(_scrollBottom-_cursorY+1-count)*_cols);memset(_underlineStyles+(_scrollBottom-count+1)*_cols,0,count*_cols);}TCell b=[self blankCell];for(NSUInteger i=(_scrollBottom-count+1)*_cols;i<=_scrollBottom*_cols+_cols-1;i++)_cells[i]=b;[_linksByCell removeAllObjects];[self markDamageX:0 y:_cursorY width:_cols height:_scrollBottom-_cursorY+1]; }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
- (void)finishOSC:(NSString *)osc __attribute__((objc_direct)) {
    if([osc hasPrefix:@"bsu"]||[osc hasPrefix:@"esu"]){_synchronizedUpdates=[osc hasPrefix:@"bsu"];return;}
    if([osc hasPrefix:@"777;term-keybinding-capture;"]){NSString *token=[osc substringFromIndex:28];if(token.length&&token.length<=64){__weak typeof(self) weakSelf=self;void(^activate)(void)=^{__strong typeof(weakSelf) self=weakSelf;if(!self)return;self->_keybindingCaptureToken=[token copy];[self sendString:[NSString stringWithFormat:@"TERMATICABIND:READY:%@\n",token]];__weak typeof(self) expiringSelf=self;dispatch_after(dispatch_time(DISPATCH_TIME_NOW,35*NSEC_PER_SEC),dispatch_get_main_queue(),^{__strong typeof(expiringSelf) self=expiringSelf;if(self&&[self->_keybindingCaptureToken isEqual:token])self->_keybindingCaptureToken=nil;});};if(NSThread.isMainThread)activate();else dispatch_async(dispatch_get_main_queue(),activate);}return;}
    if([osc hasPrefix:@"777;term-keybinding-cancel;"]){NSString *token=[osc substringFromIndex:27];__weak typeof(self) weakSelf=self;void(^cancel)(void)=^{__strong typeof(weakSelf) self=weakSelf;if(self&&[self->_keybindingCaptureToken isEqual:token])self->_keybindingCaptureToken=nil;};if(NSThread.isMainThread)cancel();else dispatch_async(dispatch_get_main_queue(),cancel);return;}
    if([osc hasPrefix:@"1337;File="]){[self parseIterm2Image:osc];return;}
    if(osc.length>0&&[osc characterAtIndex:0]=='q'){[self parseSixel:osc];return;}
    NSArray *parts=[osc componentsSeparatedByString:@";"];
    if(parts.count>1 && ([parts[0] isEqualToString:@"0"]||[parts[0] isEqualToString:@"2"])) {
        NSString *title=[[parts subarrayWithRange:NSMakeRange(1,parts.count-1)] componentsJoinedByString:@";"];
        if(self.titleChanged){void(^changed)(NSString *)=[self.titleChanged copy];dispatch_async(dispatch_get_main_queue(),^{changed(title);});}
    } else if (self.config.oscIntegration&&[osc hasPrefix:@"7;file://"]) {
        NSString *urlString=[osc substringFromIndex:2]; NSURL *url=[NSURL URLWithString:urlString];
        if(url.path.length&&self.cwdChanged){void(^changed)(NSString *)=[self.cwdChanged copy];NSString *path=url.path;dispatch_async(dispatch_get_main_queue(),^{changed(path);});}
    } else if(self.config.oscIntegration&&[osc hasPrefix:@"8;"]){
        NSRange first=[osc rangeOfString:@";"],second=first.location==NSNotFound?NSMakeRange(NSNotFound,0):[osc rangeOfString:@";" options:0 range:NSMakeRange(NSMaxRange(first),osc.length-NSMaxRange(first))];NSString *url=second.location==NSNotFound?@"":[osc substringFromIndex:NSMaxRange(second)];_currentLink=url.length?url:nil;
    } else if([osc hasPrefix:@"133;"]){
        NSString *mark=parts.count>1?parts[1]:@"";
        // A new PTY is deliberately a fresh terminal. Anchor its first real shell
        // prompt after startup hooks have finished so no prior/startup cursor row can
        // make a reopened window begin partway down the viewport.
        if(_freshLaunchAwaitingPrompt&&[mark isEqual:@"A"]){_freshLaunchAwaitingPrompt=NO;[self eraseDisplay:2];[self clearHistory];_cursorX=_cursorY=0;[self resetRowOrder];_historyOffset=0;_inlineViewportMode=NO;_inlineViewportTop=0;[_commandMarks removeAllObjects];[_linksByCell removeAllObjects];[_inlineImages removeAllObjects];[self markAllDamage];TLog(@"Fresh shell prompt anchored at row zero");}
        if(self.config.oscIntegration){NSMutableDictionary *entry=[@{@"mark":mark,@"row":@(_historyCount+_cursorY)} mutableCopy];if([mark isEqual:@"D"]&&parts.count>2)entry[@"status"]=parts[2];[_commandMarks addObject:entry];if(_commandMarks.count>2048)[_commandMarks removeObjectsInRange:NSMakeRange(0,_commandMarks.count-2048)];}
    } else if(parts.count>=3&&[parts[0] isEqual:@"4"]){for(NSUInteger i=1;i+1<parts.count;i+=2){NSInteger index=[parts[i] integerValue];if(index<0||index>255)continue;if([parts[i+1] isEqual:@"?"]){[self sendString:[NSString stringWithFormat:@"\033]4;%ld;rgb:%02x%02x/%02x%02x/%02x%02x\033\\",(long)index,(unsigned)((_palette256[index]>>16)&255),(unsigned)((_palette256[index]>>16)&255),(unsigned)((_palette256[index]>>8)&255),(unsigned)((_palette256[index]>>8)&255),(unsigned)(_palette256[index]&255),(unsigned)(_palette256[index]&255)]];}else{uint32_t color=0;if(TParseOSCColor(parts[i+1],&color))_palette256[index]=color;}}_palette256Valid=YES;[self setNeedsDisplay:YES];
    } else if([parts[0] isEqual:@"104"]){if(parts.count==1){for(NSUInteger i=0;i<256;i++)_palette256[i]=[self colorFor256:(int)i];}else for(NSUInteger i=1;i<parts.count;i++){NSInteger index=[parts[i] integerValue];if(index>=0&&index<256)_palette256[index]=[self colorFor256:(int)index];}_palette256Valid=YES;[self setNeedsDisplay:YES];
    } else if(parts.count>1&&([parts[0] isEqual:@"10"]||[parts[0] isEqual:@"11"]||[parts[0] isEqual:@"12"])&&[parts[1] isEqual:@"?"]){
        NSColor *color=[parts[0] isEqual:@"10"]?self.config.foreground:([parts[0] isEqual:@"11"]?self.config.background:self.config.cursor);[self sendString:[NSString stringWithFormat:@"\033]%@;%@\033\\",parts[0],TOSCColor(color)]];
    } else if(parts.count>2&&[parts[0] isEqual:@"52"]){
        NSString *rawSelector=[parts[1] isKindOfClass:NSString.class]?parts[1]:@"",*selector=rawSelector.length?rawSelector:@"c",*payload=[[parts subarrayWithRange:NSMakeRange(2,parts.count-2)] componentsJoinedByString:@";"],*policy=[payload isEqual:@"?"]?self.config.clipboardRead:self.config.clipboardWrite;__weak typeof(self) weakSelf=self;
        dispatch_async(dispatch_get_main_queue(),^{__strong typeof(weakSelf) self=weakSelf;if(!self)return;BOOL allowed=[policy isEqual:@"allow"];if([policy isEqual:@"ask"]){NSAlert *alert=[NSAlert new];alert.messageText=[payload isEqual:@"?"]?@"Allow terminal clipboard access?":@"Allow terminal software to change the clipboard?";alert.informativeText=@"The request came from software running inside this terminal.";[alert addButtonWithTitle:@"Allow Once"];[alert addButtonWithTitle:@"Deny"];alert.alertStyle=NSAlertStyleWarning;allowed=[alert runModal]==NSAlertFirstButtonReturn;}if(!allowed){if([payload isEqual:@"?"])[self sendString:[NSString stringWithFormat:@"\033]52;%@;\033\\",selector]];return;}if([payload isEqual:@"?"]){NSString *text=[NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString]?:@"";NSData *data=[text dataUsingEncoding:NSUTF8StringEncoding];if(data.length>1048576)data=[data subdataWithRange:NSMakeRange(0,1048576)];[self sendString:[NSString stringWithFormat:@"\033]52;%@;%@\033\\",selector,[data base64EncodedStringWithOptions:0]]];}else if(payload.length<=1398104){NSData *data=[[NSData alloc]initWithBase64EncodedString:payload options:0];NSString *text=data.length<=1048576?[[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding]:nil;if(text){[NSPasteboard.generalPasteboard clearContents];[NSPasteboard.generalPasteboard setString:text forType:NSPasteboardTypeString];}}});
    } else if(parts.count>1&&([parts[0] isEqual:@"9"]||[parts[0] isEqual:@"777"])){
        NSString *message=[[parts subarrayWithRange:NSMakeRange(1,parts.count-1)] componentsJoinedByString:@";"];if(message.length){dispatch_async(dispatch_get_main_queue(),^{NSUserNotification *notice=[NSUserNotification new];notice.title=@"Terminal";notice.informativeText=[message substringToIndex:MIN((NSUInteger)512,message.length)];[NSUserNotificationCenter.defaultUserNotificationCenter deliverNotification:notice];});}
    }
}
#pragma clang diagnostic pop
- (void)resetTerminal {TDecoderReset(&_decoder);_currentFG=_currentBG=TDefaultColor; _currentFlags=0; _cursorX=_cursorY=0;_scrollTop=0;_scrollBottom=_rows-1;_kittyKeyboardFlags=_mainKittyKeyboardFlags=_alternateKittyKeyboardFlags=0;[_mainKittyKeyboardStack removeAllObjects];[_alternateKittyKeyboardStack removeAllObjects];_modifyOtherKeys=0;_applicationCursorKeys=NO;_applicationCursorStyle=nil;_autoWrap=YES;_alternateScroll=NO;_focusReporting=NO;_mouseTrackingMode=0;_utf8Mouse=NO;_sgrMouse=NO;_urxvtMouse=NO;_pixelMouse=NO;_synchronizedUpdates=NO;_inlineViewportMode=NO;_inlineViewportTop=0;_g0SpecialGraphics=_g1SpecialGraphics=_activeG1=NO;_charsetDesignation=0;_hasLastEmittedCodepoint=NO;_currentLink=nil;[_commandMarks removeAllObjects];[_linksByCell removeAllObjects];if(_alternateScreen)[self leaveAlternateScreen];[self eraseDisplay:2]; }
- (void)clearTerminal { [self eraseDisplay:2]; _cursorX=_cursorY=0; [self clearHistory]; [self refreshTextView];[self setNeedsDisplay:YES]; }
- (void)clearScrollbackPreservingPrompt {
    [self clearHistory];_historyOffset=0;_hasSelection=NO;
    uint8_t formFeed=0x0C;[self sendBytes:&formFeed length:1];
    [self refreshTextView];[self setNeedsDisplay:YES];
}

- (const TCell *)lineAtVisibleIndex:(NSInteger)index temporary:(NSData **)temporary {
    if(_inlineViewportMode&&_historyOffset>0&&_inlineViewportTop>0&&_inlineViewportTop<_rows&&index>=(NSInteger)_inlineViewportTop&&index<(NSInteger)_rows)return [self cellsForRow:(NSUInteger)index];
    NSInteger logical=(NSInteger)_historyCount-(NSInteger)_historyOffset+index;
    return [self lineAtDocumentIndex:logical temporary:temporary];
}
- (const TCell *)lineAtDocumentIndex:(NSInteger)logical temporary:(NSData **)temporary {
    NSInteger totalHistory=(NSInteger)_historyCount;
    if(logical<totalHistory&&logical>=0){
        THistoryRow *line=&_historyRows[(_historyStart+logical)%_historyCapacity];
        NSUInteger n=MIN(_cols,line->count);
        [_scratchLine setLength:_cols*sizeof(TCell)];
        TCell *cells=_scratchLine.mutableBytes;
        if(line->packedWidth){
            const uint32_t *words=line->storage;
            const THistoryColor *runs=(const THistoryColor *)(words+line->packedWidth);
            uint32_t fg=line->fg,bg=line->bg,next=0;
            for(NSUInteger i=0;i<n;i++){
                if(next<line->changes&&runs[next].start==i){
                    fg=runs[next].fg;bg=runs[next].bg;next++;
                }
                if(line->byteCells){
                    cells[i].ch=((const uint8_t *)words)[i];
                    cells[i].flags=0;
                }else memcpy(cells+i,words+i,4);
                cells[i].fg=fg;cells[i].bg=bg;
            }
        }else if(n)memcpy(cells,line->storage,n*sizeof(TCell));
        if(n==_cols&&n&&(cells[n-1].flags&TWide))n--;
        if(n<_cols){
            TCell blank=[self blankCell];
            for(NSUInteger i=n;i<_cols;i++)cells[i]=blank;
        }
        *temporary=_scratchLine;return cells;
    }
    NSInteger row=logical-totalHistory;
    if(row>=0 && row<(NSInteger)_rows)return [self cellsForRow:(NSUInteger)row];
    return NULL;
}
- (NSInteger)documentRowForVisibleRow:(NSInteger)row {
    if(_inlineViewportMode&&_historyOffset>0&&_inlineViewportTop>0&&_inlineViewportTop<_rows&&row>=(NSInteger)_inlineViewportTop)return (NSInteger)_historyCount+row;
    return (NSInteger)_historyCount-(NSInteger)_historyOffset+row;
}
- (TRenderSnapshot *)renderSnapshot {
    @synchronized(self){
        NSUInteger cellCount=_rows*_cols,rowBytes=_cols*sizeof(TCell);
        BOOL live=_historyOffset==0&&!_inlineViewportMode;
        BOOL reuse=live&&_liveSnapshot&&!_damageFull&&_snapshotRows.count==_rows&&_snapshotColumns==_cols;
        NSMutableArray<NSData *> *changed=reuse?nil:[NSMutableArray arrayWithCapacity:_rows];
        NSUInteger first=reuse?(_damageValid?_damageMinY:_rows):0;
        NSUInteger end=reuse?MIN(_rows,_damageMaxY):_rows;
        for(NSUInteger row=first;row<end;row++){
            [self sanitizeWideCellsInRow:[self cellsForRow:row] logicalRow:row];
            NSData *hold=nil;
            const TCell *source=live?[self cellsForRow:row]:[self lineAtVisibleIndex:(NSInteger)row temporary:&hold];
            if(reuse&&source&&!memcmp(_snapshotRows[row].bytes,source,rowBytes))continue;
            if(!changed)changed=[_snapshotRows mutableCopy];
            changed[row]=source?[NSData dataWithBytes:source length:rowBytes]:[NSMutableData dataWithLength:rowBytes];
        }
        if(changed)_snapshotRows=[changed copy];
        _snapshotColumns=_cols;
        _liveSnapshot=live;
        NSUInteger maskLength=cellCount;static NSCache<NSNumber *,NSData *> *TZeroMasks=nil;static dispatch_once_t once;dispatch_once(&once,^{TZeroMasks=[NSCache new];TZeroMasks.countLimit=16;});
        NSNumber *maskKey=@(maskLength);NSData *zero=[TZeroMasks objectForKey:maskKey];if(!zero){zero=[[NSMutableData dataWithLength:maskLength] copy];[TZeroMasks setObject:zero forKey:maskKey];}
        NSData *underlines=zero;
        if(_underlineStyles&&memcmp(_underlineStyles,zero.bytes,cellCount)){
            NSMutableData *ordered=[NSMutableData dataWithLength:cellCount];if(_underlineStyles){uint8_t *destinationUnderlines=ordered.mutableBytes;for(NSUInteger row=0;row<_rows;row++)memcpy(destinationUnderlines+row*_cols,_underlineStyles+[self physicalRowForRow:row]*_cols,_cols);}
            underlines=ordered;
        }
        NSData *selection=_hasSelection?[NSMutableData dataWithLength:maskLength]:zero,*search=_searchResults.count?[NSMutableData dataWithLength:maskLength]:zero,*links=(_historyOffset==0&&_linksByCell.count)?[NSMutableData dataWithLength:maskLength]:zero;
        if(_hasSelection){
            uint8_t *bytes=[(NSMutableData *)selection mutableBytes];
            NSInteger a=(NSInteger)_selectionStart.y*(NSInteger)_cols+(NSInteger)_selectionStart.x;
            NSInteger b=(NSInteger)_selectionEnd.y*(NSInteger)_cols+(NSInteger)_selectionEnd.x;
            for(NSUInteger row=0;row<_rows;row++){
                NSInteger start=[self documentRowForVisibleRow:row]*(NSInteger)_cols;
                NSInteger first=MAX(0,MIN(a,b)-start),end=MIN((NSInteger)_cols,MAX(a,b)-start+1);
                if(end>first)memset(bytes+row*_cols+first,1,end-first);
            }
        }
        if(_searchActive&&_searchIndex<_searchResults.count){
            NSDictionary *hit=_searchResults[_searchIndex];
            NSInteger row=[hit[@"row"] integerValue]-(NSInteger)_historyCount+_historyOffset;
            NSRange range=NSIntersectionRange(NSRangeFromString(hit[@"range"]),NSMakeRange(0,_cols));
            if(row>=0&&row<(NSInteger)_rows&&range.length)
                memset((uint8_t *)[(NSMutableData *)search mutableBytes]+row*_cols+range.location,1,range.length);
        }
        if(_historyOffset==0&&_linksByCell.count){
            uint8_t *bytes=[(NSMutableData *)links mutableBytes];
            NSUInteger *logical=malloc(_rows*sizeof(NSUInteger));
            if(logical){
                for(NSUInteger row=0;row<_rows;row++)logical[[self physicalRowForRow:row]]=row;
                for(NSNumber *key in _linksByCell){
                    NSUInteger idx=key.unsignedIntegerValue;
                    if(idx<cellCount)bytes[logical[idx/_cols]*_cols+idx%_cols]=1;
                }
                free(logical);
            }
        }
        CGFloat scale=self.window.screen.backingScaleFactor?:NSScreen.mainScreen.backingScaleFactor?:1;
        TRenderMetrics metrics={_rows,_cols,_cellWidth,_cellHeight,scale,self.bounds.size.width,self.bounds.size.height};
        NSRange damaged=_damageValid?NSMakeRange(_damageMinY,MAX((NSUInteger)1,_damageMaxY-_damageMinY)):NSMakeRange(0,0);
        if(!_cachedPlainPalette){NSMutableArray<NSNumber *> *plain=[NSMutableArray array];for(NSColor *color in self.config.plainTextPalette)[plain addObject:@(TRGB(color))];_cachedPlainPalette=[plain copy];}
        BOOL cursorActive=self.activeTerminal,cursorFocused=cursorActive&&self.window.isKeyWindow&&self.window.firstResponder==self,pinnedInlineCursor=_inlineViewportMode&&_inlineViewportTop>0&&_cursorY>=_inlineViewportTop,cursorShown=_cursorVisible&&(!_cursorBlink||_cursorBlinkVisible)&&(_historyOffset==0||pinnedInlineCursor)&&cursorFocused;
        NSString *cursorStyle=_applicationCursorStyle?:self.config.cursorStyle?:@"block";
        CGFloat left=self.config.padding+self.leadingOverlayInset,top=self.config.padding+self.topContentInset;
        if(!_snapshotStyle||_damageFull||[_snapshotStyle[@"left"] doubleValue]!=left||
           [_snapshotStyle[@"top"] doubleValue]!=top||[_snapshotStyle[@"cursorFocused"] boolValue]!=cursorFocused||
           ![_snapshotStyle[@"cursorStyle"] isEqual:cursorStyle]||[_snapshotStyle[@"tiled"] boolValue]!=self.tiledRendering){
        NSFont *fallback=_font?:[NSFont monospacedSystemFontOfSize:self.config.fontSize weight:NSFontWeightRegular];
        _snapshotStyle=@{@"foreground":@(TRGB(self.config.foreground)),@"background":@(TRGB(self.config.background)),@"backgroundAlpha":@0,@"cursor":@(TRGB(self.config.cursor)),@"accent":@(TRGB(self.config.accent)),@"selection":@(TRGB(self.config.selection)),@"plainPalette":_cachedPlainPalette,@"colorize":@(self.config.colorizePlainText),@"font":_font?:fallback,@"boldFont":_boldFont?:_font?:fallback,@"italicFont":_italicFont?:_font?:fallback,@"left":@(self.config.padding+self.leadingOverlayInset),@"top":@(self.config.padding+self.topContentInset),@"cursorStyle":_applicationCursorStyle?:self.config.cursorStyle?:@"block",@"cursorFocused":@(cursorFocused),@"cursorThickness":@(self.config->cursorThickness),@"cursorBlockOpacity":@(self.config->cursorBlockOpacity),@"cursorInactiveOpacity":@(self.config->cursorInactiveOpacity),@"scrollbarWidth":@(self.config->scrollbarWidth),@"scrollbarMargin":@(self.config->scrollbarMargin),@"scrollbarMinimumThumb":@(self.config->scrollbarMinimumThumb),@"scrollbarOpacity":@(self.config->scrollbarOpacity),@"glow":@(self.config.glow),@"scanlines":@(self.config.scanlines),@"scanlineSpacing":@(self.config->scanlineSpacing),@"scanlineThickness":@(self.config->scanlineThickness),@"vignette":@(self.config.vignette),@"vignetteLayers":@(self.config->vignetteLayers),@"tiled":@(self.tiledRendering)};
        }
        NSDictionary *style=_snapshotStyle;
        NSUInteger presentedCursorX=_cols?MIN(_cursorX,_cols-1):0,presentedCursorY=_rows?MIN(_cursorY,_rows-1):0;
        return [[TRenderSnapshot alloc]initWithGeneration:++_renderGeneration metrics:metrics cells:nil cellRows:_snapshotRows underlineStyles:underlines selectionMask:selection searchMask:search linkMask:links graphemes:_graphemes style:style links:_linksByCell images:_inlineImages cursorX:presentedCursorX cursorY:presentedCursorY cursorVisible:cursorShown historyCount:_historyCount historyOffset:_historyOffset fullDamage:_damageFull damagedRows:damaged];
    }
}
#if TERMATICA_BENCHMARKS
- (TRenderSnapshot *)consumeTestFrame:(BOOL)forceFull {
    @synchronized(self){
        if(forceFull)[self markAllDamage];
        TRenderSnapshot *frame=[self renderSnapshot];
        [self takeDamageRect];
        return frame;
    }
}
- (void)setDisplaySnapshotForRendererSelfTest:(TRenderSnapshot *)snapshot {_displaySnapshot=snapshot;}
- (BOOL)configureRendererForSnapshotSelfTest:(TRenderSnapshot *)snapshot {if(!snapshot.isValid||!_renderBackend)return NO;NSError *error=nil;BOOL configured=[_renderBackend configureWithMetrics:snapshot.metrics error:&error];if(configured&&_metalBackend)[_metalBackend setPresentationFrame:self.bounds scale:snapshot.metrics.scale];return configured;}
- (void)presentSnapshotForRendererSelfTest:(TRenderSnapshot *)snapshot {if(snapshot.isValid&&_renderBackend)[_renderBackend presentSnapshot:snapshot];}
- (NSDictionary *)metalFrameCaptureForRendererSelfTest {
    return [_metalBackend validationFrameCapture]?:@{};
}
- (NSDictionary *)metalCacheDiagnosticsForRendererSelfTest {return [_metalBackend cacheDiagnostics]?:@{};}
- (NSDictionary *)metalSchedulerDiagnosticsForRendererSelfTest {return [_metalBackend schedulerDiagnostics]?:@{};}
- (void)purgeMetalCachesForRendererSelfTest {[_metalBackend purgeCachesForValidation];}
#endif
- (BOOL)cellSelectedX:(NSUInteger)x y:(NSUInteger)y {
    if(!_hasSelection)return NO;
    NSInteger a=(NSInteger)_selectionStart.y*(NSInteger)_cols+(NSInteger)_selectionStart.x;
    NSInteger b=(NSInteger)_selectionEnd.y*(NSInteger)_cols+(NSInteger)_selectionEnd.x;
    if(a>b){NSInteger t=a;a=b;b=t;} NSInteger p=[self documentRowForVisibleRow:(NSInteger)y]*(NSInteger)_cols+(NSInteger)x;
    return p>=a&&p<=b;
}
- (NSString *)stringForCodepoint:(uint32_t)cp {if(cp>=TClusterBase){NSUInteger index=cp-TClusterBase;return index<_graphemes.count?_graphemes[index]:@"\uFFFD";}if(cp<=0xFFFF)return [NSString stringWithCharacters:(unichar[]){(unichar)(cp?:' ')} length:1];if(cp>0x10FFFF)return @"\uFFFD";uint32_t v=cp-0x10000;unichar pair[2]={(unichar)(0xD800+(v>>10)),(unichar)(0xDC00+(v&0x3FF))};return [NSString stringWithCharacters:pair length:2];}
static double TBulkInterval(NSUInteger lines,CFTimeInterval duration){
    if(duration<=0||duration>=0.15)return 0;
    double rate=lines/duration;
    if(rate>=1000)return 1.0/12;
    if(rate>=400)return 1.0/30;
    return 0;
}
- (void)refreshTextView {
    if(!NSThread.isMainThread){
        @synchronized(self){if(_synchronizedUpdates||_backgroundHidden||_refreshBlocked||_refreshEnqueued)return;_refreshEnqueued=YES;}
        __weak typeof(self) weakSelf=self;
        dispatch_async(dispatch_get_main_queue(),^{
            __strong typeof(weakSelf) self=weakSelf;if(!self)return;
            @synchronized(self){self->_refreshEnqueued=NO;}
            [self refreshTextView];
        });
        return;
    }
    if(self.hidden)return;
    CFTimeInterval now=CACurrentMediaTime();
    BOOL interactive=_inputTime>0&&now-_inputTime<0.1;
    if(_displayScheduled&&(!interactive||_urgentFramePending))return;
    _urgentFramePending=interactive;
    NSScreen *screen=self.window.screen?:NSScreen.mainScreen;
    NSInteger fps=MAX(60,screen.maximumFramesPerSecond);
    double interval=self.activeTerminal?1.0/fps:1.0/30;
    // Base pacing on completed intervals, not on the size of the first
    // PTY chunk after a frame. Isolated bursts retain the normal cadence.
    @synchronized(self){
        if(!self.config.adaptiveOutput||interactive||_alternateScreen||_historyOffset||now-_lastFrameTime>=0.15)
            _bulkFrames=0;
        else if(_bulkFrames>=3&&_historyGeneration!=_submittedHistory)
            interval=MAX(interval,TBulkInterval(_lastScrollRows,_lastScrollDuration));
    }
    double delay=interactive?0:MAX(0,interval-(now-_lastFrameTime));
    NSUInteger ticket=++_refreshTicket;
    _displayScheduled=YES;
    @synchronized(self){_refreshBlocked=YES;}
    __weak typeof(self) weakSelf=self;
    dispatch_block_t submit=^{@autoreleasepool{
        __strong typeof(weakSelf) self=weakSelf;
        if(!self||ticket!=self->_refreshTicket)return;
        self->_displayScheduled=NO;
        @synchronized(self){self->_refreshBlocked=NO;}
        if(self.hidden)return;
        TRenderSnapshot *snapshot;
        @synchronized(self){
            if(self->_synchronizedUpdates||!self->_damageValid||!self->_renderBackend)return;
            snapshot=[self renderSnapshot];
            self->_lastScrollDuration=CACurrentMediaTime()-self->_lastFrameTime;
            self->_lastScrollRows=self->_historyGeneration-self->_submittedHistory;
            BOOL bulk=!interactive&&!self->_alternateScreen&&!self->_historyOffset&&
                TBulkInterval(self->_lastScrollRows,self->_lastScrollDuration)>0;
            self->_bulkFrames=bulk?MIN(3,self->_bulkFrames+1):0;
            self->_submittedHistory=self->_historyGeneration;
            [self takeDamageRect];
        }
        self->_lastFrameTime=CACurrentMediaTime();
        if(self->_inputTime>0){
            if(self->_lastFrameTime-self->_inputTime<0.1){
                TLog(@"key to next submission %.2f ms",(self->_lastFrameTime-self->_inputTime)*1000);
            }
            self->_inputTime=0;
        }
        if(!interactive&&TLiveDamage(self->_displaySnapshot,snapshot,NULL))
            self->_displaySnapshot=snapshot;
        else{
            [self presentTerminalSnapshot:snapshot interactive:interactive&&!snapshot.fullDamage&&snapshot.damagedRows.length<=2];
            // Complete small echoes in the current run-loop iteration.
            if(interactive&&!self->_metalBackend&&!snapshot.fullDamage&&
               snapshot.damagedRows.length<=2&&self.window.isVisible)
                [self displayIfNeeded];
        }
        [self updateSecureKeyboardInput];if(NSWorkspace.sharedWorkspace.isVoiceOverEnabled&&!self->_accessibilityUpdatePending){self->_accessibilityUpdatePending=YES;dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{__strong typeof(weakSelf) self=weakSelf;if(!self)return;self.accessibilityValue=[self visibleText];self->_accessibilityUpdatePending=NO;});}
    }};
    // Echoes arriving through the PTY are already on the main queue here.
    // Avoid a second dispatch and let ordinary output keep its frame cap.
    if(interactive)submit();
    else dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay*NSEC_PER_SEC)),dispatch_get_main_queue(),submit);
}
- (NSDictionary *)textAttributesForForeground:(uint32_t)foreground flags:(uint8_t)flags shadow:(NSShadow *)shadow underlineStyle:(uint8_t)underlineStyle {NSNumber *key=@(((uint64_t)foreground<<16)|(flags<<8)|underlineStyle);NSDictionary *cached=_attributeCache[key];if(cached)return cached;NSFont *font=(flags&TBold)?_boldFont:((flags&TItalic)?_italicFont:_font);CGFloat glyphAdvance=font==_font?_cachedGlyphAdvance:[@"M" sizeWithAttributes:@{NSFontAttributeName:font}].width,cellKern=_cellWidth-glyphAdvance;BOOL ligatures=[self.config.fontFeatures containsObject:@"liga"];NSMutableDictionary *attrs=[@{NSFontAttributeName:font,NSForegroundColorAttributeName:TColor(foreground),NSKernAttributeName:@(cellKern),NSLigatureAttributeName:@(ligatures)} mutableCopy];if(shadow)attrs[NSShadowAttributeName]=shadow;if(flags&TUnderline){NSInteger style=NSUnderlineStyleSingle;if(underlineStyle==2)style=NSUnderlineStyleThick;else if(underlineStyle==3)style=NSUnderlineStyleSingle|NSUnderlinePatternDash;else if(underlineStyle==4)style=NSUnderlineStyleSingle|NSUnderlinePatternDot;else if(underlineStyle==5)style=NSUnderlineStyleSingle|NSUnderlinePatternDashDot;attrs[NSUnderlineStyleAttributeName]=@(style);}if(_attributeCache.count>=1024){NSEnumerator *e=[_attributeCache keyEnumerator];NSNumber *evict=[e nextObject];if(evict)[_attributeCache removeObjectForKey:evict];}_attributeCache[key]=attrs;return attrs;}
- (NSDictionary *)textAttributesForForeground:(uint32_t)foreground flags:(uint8_t)flags shadow:(NSShadow *)shadow {return [self textAttributesForForeground:foreground flags:flags shadow:shadow underlineStyle:0];}
- (NSDictionary *)snapshotTextAttributes:(TRenderSnapshot *)snapshot foreground:(uint32_t)foreground flags:(uint8_t)flags shadow:(NSShadow *)shadow underlineStyle:(uint8_t)underlineStyle {
    (void)snapshot;
    return [self textAttributesForForeground:foreground flags:flags shadow:shadow underlineStyle:underlineStyle];
}
- (NSDictionary *)wideSnapshotTextAttributes:(TRenderSnapshot *)snapshot foreground:(uint32_t)foreground flags:(uint8_t)flags shadow:(NSShadow *)shadow underlineStyle:(uint8_t)underlineStyle {
    (void)snapshot;NSNumber *key=@(((uint64_t)foreground<<16)|(flags<<8)|underlineStyle);NSDictionary *cached=_wideAttributeCache[key];if(cached)return cached;
    NSMutableDictionary *attributes=[[self textAttributesForForeground:foreground flags:flags shadow:shadow underlineStyle:underlineStyle] mutableCopy];[attributes removeObjectForKey:NSKernAttributeName];
    if(_wideAttributeCache.count>=1024){NSNumber *evict=_wideAttributeCache.keyEnumerator.nextObject;if(evict)[_wideAttributeCache removeObjectForKey:evict];}_wideAttributeCache[key]=attributes;return attributes;
}
- (NSString *)stringForSnapshot:(TRenderSnapshot *)snapshot codepoint:(uint32_t)codepoint {
    if(codepoint>=TClusterBase){NSUInteger index=codepoint-TClusterBase;return index<snapshot.graphemes.count?snapshot.graphemes[index]:@"\uFFFD";}
    if(!codepoint)codepoint=' ';if(codepoint<=0xFFFF){unichar value=(unichar)codepoint;return [NSString stringWithCharacters:&value length:1];}
    if(codepoint>0x10FFFF)return @"\uFFFD";uint32_t value=codepoint-0x10000;unichar pair[2]={(unichar)(0xD800+(value>>10)),(unichar)(0xDC00+(value&0x3FF))};return [NSString stringWithCharacters:pair length:2];
}
- (NSRect)pixelAlignedBlockRect:(TBlockElementRect)part cellX:(CGFloat)cellX cellY:(CGFloat)cellY width:(CGFloat)width height:(CGFloat)height scale:(CGFloat)scale {
    scale=MAX((CGFloat)1,scale);CGFloat x0=round((cellX+part.x*width)*scale)/scale,x1=round((cellX+(part.x+part.width)*width)*scale)/scale,y0=round((cellY+part.y*height)*scale)/scale,y1=round((cellY+(part.y+part.height)*height)*scale)/scale;return NSMakeRect(x0,y0,x1-x0,y1-y0);
}
- (void)drawBlockUnderlineAtX:(CGFloat)x y:(CGFloat)y width:(CGFloat)width font:(NSFont *)font foreground:(uint32_t)foreground style:(uint8_t)style scale:(CGFloat)scale {
    scale=MAX((CGFloat)1,scale);CGFloat thickness=MAX(1.0/scale,font.underlineThickness)*(style==2?2:1),position=0;[TColor(foreground)setFill];if(style<=2){NSRectFill(NSMakeRect(x,y-thickness,width,thickness));return;}while(position<width){CGFloat length=style==4?1:(style==5&&fmod(position,9)>=6?1:4);length=MIN(length,width-position);NSRectFill(NSMakeRect(x+position,y-thickness,length,thickness));position+=style==4?3:(style==5?(length==1?3:6):6);}
}
- (void)drawRect:(NSRect)dirtyRect {
    TRenderSnapshot *snapshot=_displaySnapshot?:[self renderSnapshot];if(!snapshot.isValid)return;
    NSDictionary *style=snapshot.style;NSUInteger rows=snapshot.metrics.rows,columns=snapshot.metrics.columns;CGFloat cellWidth=snapshot.metrics.cellWidth,cellHeight=snapshot.metrics.cellHeight,left=[style[@"left"] doubleValue],top=[style[@"top"] doubleValue];
    uint32_t defaultForeground=[style[@"foreground"] unsignedIntValue],defaultBackground=[style[@"background"] unsignedIntValue],cursorColor=[style[@"cursor"] unsignedIntValue],accent=[style[@"accent"] unsignedIntValue],selectionColor=[style[@"selection"] unsignedIntValue];NSString *cursorStyle=style[@"cursorStyle"]?:@"block";BOOL drawCursor=snapshot.cursorVisible;if(_intelCursorOverlay&&!_metalBackend)drawCursor=NO;BOOL blockCursor=drawCursor&&[cursorStyle isEqual:@"block"];
    [[TColor(defaultBackground) colorWithAlphaComponent:[style[@"backgroundAlpha"] doubleValue]]setFill];NSRectFillUsingOperation(dirtyRect,NSCompositingOperationCopy);
    NSInteger firstRow=MAX(0,(NSInteger)floor((NSMinY(dirtyRect)-top)/MAX(1,cellHeight))),lastRow=MIN((NSInteger)rows,(NSInteger)ceil((NSMaxY(dirtyRect)-top)/MAX(1,cellHeight))),firstColumn=MAX(0,(NSInteger)floor((NSMinX(dirtyRect)-left)/MAX(1,cellWidth))),lastColumn=MIN((NSInteger)columns,(NSInteger)ceil((NSMaxX(dirtyRect)-left)/MAX(1,cellWidth)));if(lastRow<firstRow)lastRow=firstRow;if(lastColumn<firstColumn)lastColumn=firstColumn;
    NSShadow *shadow=nil;CGFloat glow=[style[@"glow"] doubleValue];if(glow>0){shadow=[NSShadow new];shadow.shadowColor=[TColor(accent) colorWithAlphaComponent:glow];shadow.shadowBlurRadius=1+glow*3;shadow.shadowOffset=NSZeroSize;
        // Include neighboring glyphs whose shadows fall inside the clip.
        NSInteger halo=(NSInteger)ceil(3*shadow.shadowBlurRadius/MAX(1,cellWidth))+1;
        firstColumn=MAX(0,firstColumn-halo);
        lastColumn=MIN((NSInteger)columns,lastColumn+halo);
    }
    const uint8_t *underlines=snapshot.underlineStyles.bytes,*selected=snapshot.selectionMask.bytes,*searched=snapshot.searchMask.bytes,*linked=snapshot.linkMask.bytes;NSArray<NSNumber *> *plain=style[@"plainPalette"];NSUInteger plainCount=[style[@"colorize"] boolValue]?MIN((NSUInteger)8,plain.count):0;
    [_glyphScratch setLength:MAX((NSUInteger)1,columns*2)*sizeof(unichar)];[_colorScratch setLength:MAX((NSUInteger)1,columns)*sizeof(uint32_t)];unichar *glyphs=_glyphScratch.mutableBytes;uint32_t *plainForegrounds=_colorScratch.mutableBytes;
    for(NSInteger y=firstRow;y<lastRow;y++){[NSGraphicsContext saveGraphicsState];NSRectClip(NSMakeRect(left,top+y*cellHeight,columns*cellWidth,cellHeight));const TCell *line=[snapshot cellsForRow:y];BOOL inToken=NO;NSUInteger token=0;
        for(NSUInteger column=0;column<(NSUInteger)lastColumn;column++){BOOL whitespace=!line[column].ch||line[column].ch==' '||line[column].ch=='\t';if(whitespace)inToken=NO;else if(!inToken){inToken=YES;token++;}plainForegrounds[column]=plainCount&&!whitespace?[plain[(token-1)%plainCount] unsignedIntValue]:defaultForeground;}
        NSInteger x=firstColumn;while(x<lastColumn){NSUInteger index=y*columns+x;TCell cell=line[x];BOOL inverse=(cell.flags&TInverse)!=0,cursorCell=blockCursor&&(NSUInteger)y==snapshot.cursorY&&(NSUInteger)x==snapshot.cursorX;uint32_t background=cursorCell?cursorColor:(inverse?(cell.fg==TDefaultColor?defaultForeground:cell.fg):(cell.bg==TDefaultColor?defaultBackground:cell.bg));if(!cursorCell&&searched[index])background=accent;BOOL paintsBackground=cursorCell||TRenderShouldPaintCellBackground(cell.bg,TDefaultColor,inverse,background,defaultBackground);NSInteger kind=cursorCell?4:(selected[index]?1:(searched[index]?3:(paintsBackground?2:0))),start=x;x++;while(x<lastColumn){NSUInteger nextIndex=y*columns+x;TCell next=line[x];BOOL nextInverse=(next.flags&TInverse)!=0,nextCursor=blockCursor&&(NSUInteger)y==snapshot.cursorY&&(NSUInteger)x==snapshot.cursorX;uint32_t nextBackground=nextCursor?cursorColor:(nextInverse?(next.fg==TDefaultColor?defaultForeground:next.fg):(next.bg==TDefaultColor?defaultBackground:next.bg));if(!nextCursor&&searched[nextIndex])nextBackground=accent;BOOL nextPaintsBackground=nextCursor||TRenderShouldPaintCellBackground(next.bg,TDefaultColor,nextInverse,nextBackground,defaultBackground);NSInteger nextKind=nextCursor?4:(selected[nextIndex]?1:(searched[nextIndex]?3:(nextPaintsBackground?2:0)));if(nextKind!=kind||((kind==2||kind==4)&&nextBackground!=background))break;x++;}if(kind){[TColor(kind==4?cursorColor:(kind==1?selectionColor:(kind==3?accent:background)))setFill];NSRectFill(NSMakeRect(left+start*cellWidth,top+y*cellHeight,(x-start)*cellWidth,cellHeight));}}
        if(drawCursor&&(NSUInteger)y==snapshot.cursorY&&!blockCursor){[TColor(cursorColor)setFill];NSRectFill(TCursorRect(snapshot));}
        // A partial repaint may start on the second half of a wide glyph
        // in an unchanged row. Its leading cell owns the drawing operation.
        x=firstColumn;
        if(x>0&&x<lastColumn&&(line[x].flags&TContinuation))x--;
        while(x<lastColumn){NSUInteger index=y*columns+x;TCell cell=line[x];if(cell.flags&TContinuation){x++;continue;}BOOL inverse=(cell.flags&TInverse)!=0,cursorCell=blockCursor&&(NSUInteger)y==snapshot.cursorY&&(NSUInteger)x==snapshot.cursorX;uint32_t foreground=cursorCell||searched[index]?defaultBackground:(inverse?(cell.bg==TDefaultColor?defaultBackground:cell.bg):(cell.fg==TDefaultColor?plainForegrounds[x]:cell.fg));uint8_t flags=(cell.flags&TStyleMask)|(linked[index]?TUnderline:0),underline=underlines[index];TBlockElementRect blockRects[2];NSUInteger blockCount=TBlockElementRects(cell.ch,blockRects);if(blockCount){[TColor(foreground)setFill];CGFloat cellX=left+x*cellWidth,cellY=top+y*cellHeight;for(NSUInteger block=0;block<blockCount;block++)NSRectFill([self pixelAlignedBlockRect:blockRects[block] cellX:cellX cellY:cellY width:cellWidth height:cellHeight scale:snapshot.metrics.scale]);if(flags&TUnderline){NSFont *font=(flags&TBold)?style[@"boldFont"]:((flags&TItalic)?style[@"italicFont"]:style[@"font"]);if(!font)font=[NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];[self drawBlockUnderlineAtX:cellX y:cellY+font.ascender-font.underlinePosition width:cellWidth font:font foreground:foreground style:MAX((uint8_t)1,underline) scale:snapshot.metrics.scale];}x++;continue;}if((cell.flags&(TWide|TCluster))||cell.ch>=0x80){NSString *text=[self stringForSnapshot:snapshot codepoint:cell.ch];NSUInteger span=(cell.flags&TWide)?2:1;[NSGraphicsContext saveGraphicsState];NSRectClip(NSMakeRect(left+x*cellWidth,top+y*cellHeight,span*cellWidth,cellHeight));[text drawAtPoint:NSMakePoint(left+x*cellWidth,top+y*cellHeight) withAttributes:[self wideSnapshotTextAttributes:snapshot foreground:foreground flags:flags shadow:shadow underlineStyle:underline]];[NSGraphicsContext restoreGraphicsState];x+=span;continue;}NSInteger start=x;NSUInteger length=0;BOOL hasGlyph=NO;while(x<lastColumn){NSUInteger nextIndex=y*columns+x;TCell next=line[x];if(next.flags&(TWide|TCluster|TContinuation)||next.ch>=0x80)break;BOOL nextInverse=(next.flags&TInverse)!=0,nextCursor=blockCursor&&(NSUInteger)y==snapshot.cursorY&&(NSUInteger)x==snapshot.cursorX;uint32_t nextForeground=nextCursor||searched[nextIndex]?defaultBackground:(nextInverse?(next.bg==TDefaultColor?defaultBackground:next.bg):(next.fg==TDefaultColor?plainForegrounds[x]:next.fg));uint8_t nextFlags=(next.flags&TStyleMask)|(linked[nextIndex]?TUnderline:0);uint8_t nextUnderline=underlines[nextIndex];if(nextForeground!=foreground||nextFlags!=flags||nextUnderline!=underline)break;uint32_t codepoint=next.ch?:' ';if(codepoint!=' ')hasGlyph=YES;length=TAppendUTF16(glyphs,length,codepoint);x++;}if(hasGlyph&&length){
            NSPoint origin=NSMakePoint(left+start*cellWidth,top+y*cellHeight);
            [NSGraphicsContext saveGraphicsState];
            NSRectClip(NSMakeRect(origin.x,origin.y,(x-start)*cellWidth,cellHeight));
            if(_canDrawFixedASCII&&!(flags&(TBold|TItalic|TUnderline))&&length<=256){
                // Draw fixed-pitch runs at cell boundaries. Shaping, decorations,
                // non-ASCII text and fallback fonts stay on the AppKit path.
                CGGlyph run[256];CGPoint positions[256];
                for(NSUInteger i=0;i<length;i++){
                    run[i]=_asciiGlyphMap[glyphs[i]];
                    positions[i]=CGPointMake(i*cellWidth,0);
                }
                CGContextRef context=NSGraphicsContext.currentContext.CGContext;
                [TColor(foreground) setFill];
                [shadow set];
                CGContextTranslateCTM(context,origin.x,origin.y+ceil(_font.ascender));
                CGContextScaleCTM(context,1,-1);
                CGAffineTransform oldText=CGContextGetTextMatrix(context);
                CGContextSetTextMatrix(context,CGAffineTransformIdentity);
                CTFontDrawGlyphs((__bridge CTFontRef)_font,run,positions,length,context);
                CGContextSetTextMatrix(context,oldText);
            }else{
                NSString *text=CFBridgingRelease(CFStringCreateWithCharactersNoCopy(NULL,glyphs,length,kCFAllocatorNull));
                [text drawAtPoint:origin withAttributes:[self snapshotTextAttributes:snapshot foreground:foreground flags:flags shadow:shadow underlineStyle:underline]];
            }
            [NSGraphicsContext restoreGraphicsState];
        }}[NSGraphicsContext restoreGraphicsState];
    }
    for(NSNumber *key in snapshot.images){NSUInteger value=key.unsignedIntegerValue,row=value>>16,column=value&0xFFFF;CGImageRef image=(__bridge CGImageRef)snapshot.images[key];if(!image)continue;NSRect imageRect=NSMakeRect(left+column*cellWidth,top+row*cellHeight,CGImageGetWidth(image),CGImageGetHeight(image));if(NSIntersectsRect(imageRect,dirtyRect)){CGContextRef context=NSGraphicsContext.currentContext.CGContext;CGContextSaveGState(context);CGContextDrawImage(context,NSRectToCGRect(imageRect),image);CGContextRestoreGState(context);}}
    CGFloat scanlines=[style[@"scanlines"] doubleValue],scanlineSpacing=[style[@"scanlineSpacing"] doubleValue],scanlineThickness=[style[@"scanlineThickness"] doubleValue];if(scanlines>0){[[NSColor colorWithWhite:0 alpha:scanlines*0.10]setFill];for(CGFloat y=MAX(scanlineThickness,floor(NSMinY(dirtyRect)/scanlineSpacing)*scanlineSpacing);y<NSMaxY(dirtyRect);y+=scanlineSpacing)NSRectFillUsingOperation(NSMakeRect(NSMinX(dirtyRect),y,NSWidth(dirtyRect),scanlineThickness),NSCompositingOperationSourceOver);}
    CGFloat vignette=[style[@"vignette"] doubleValue];NSUInteger vignetteLayers=[style[@"vignetteLayers"] unsignedIntegerValue];if(vignette>0&&![style[@"tiled"] boolValue])for(NSUInteger i=0;i<vignetteLayers;i++){[[NSColor colorWithWhite:0 alpha:vignette*(vignetteLayers-i)/MAX(1.0,vignetteLayers*5.0)]setStroke];[[NSBezierPath bezierPathWithRect:NSInsetRect(self.bounds,i+0.5,i+0.5)]stroke];}
    if(snapshot.historyCount&&snapshot.historyOffset>0){CGFloat margin=[style[@"scrollbarMargin"] doubleValue],width=[style[@"scrollbarWidth"] doubleValue],track=MAX(1,NSHeight(self.bounds)-margin*2),total=snapshot.historyCount+rows,visible=rows,thumb=MAX([style[@"scrollbarMinimumThumb"] doubleValue],track*visible/MAX(visible,total)),progress=(CGFloat)snapshot.historyOffset/MAX(1,(CGFloat)snapshot.historyCount),y=margin+(track-thumb)*(1-progress);[[TColor(defaultForeground) colorWithAlphaComponent:[style[@"scrollbarOpacity"] doubleValue]]setFill];[[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(NSMaxX(self.bounds)-margin,y,width,thumb) xRadius:width/2 yRadius:width/2]fill];}
#if TERMATICA_BENCHMARKS
    _drawnGeneration=snapshot.generation;_drawnTime=CACurrentMediaTime();
#endif
}
#if TERMATICA_BENCHMARKS
- (double)benchmarkEchoTimeAtColumn:(NSUInteger)column gpuEnd:(double *)end {
    TRenderSnapshot *frame=_displaySnapshot;
    if(!frame||column>=frame.metrics.columns||[frame cellsForRow:0][column].ch!=(column?'x':'>'))return 0;
    if(_metalBackend){
        if(_echoColumn!=column+1){_echoColumn=column+1;_echoGeneration=frame.generation;}
        return [_metalBackend benchmarkPresentationForGeneration:_echoGeneration gpuEnd:end];
    }
    return _drawnGeneration>=frame.generation?_drawnTime:0;
}
#endif
- (NSPoint)cellForPoint:(NSPoint)p { NSInteger x=floor((p.x-self.config.padding-self.leadingOverlayInset)/_cellWidth),y=floor((p.y-self.config.padding-self.topContentInset)/_cellHeight); return NSMakePoint(MAX(0,MIN((NSInteger)_cols-1,x)),MAX(0,MIN((NSInteger)_rows-1,y))); }
- (NSUInteger)lastSelectableRow {
    TRenderSnapshot *snapshot=_displaySnapshot?:[self renderSnapshot];NSUInteger rows=snapshot.metrics.rows,columns=snapshot.metrics.columns,last=rows?MIN(snapshot.cursorY,rows-1):0;const TCell *cells=snapshot.cells.bytes;
    if(cells&&columns)for(NSUInteger y=rows;y>0;y--){NSUInteger row=y-1;BOOL occupied=NO;for(NSUInteger x=0;x<columns;x++){TCell cell=cells[row*columns+x];if((cell.ch&&cell.ch!=' '&&cell.ch!='\t')||cell.bg!=TDefaultColor||(cell.flags&TInverse)){occupied=YES;break;}}if(occupied){last=MAX(last,row);break;}}
    for(NSNumber *key in snapshot.images){NSUInteger value=key.unsignedIntegerValue,row=value>>16;CGImageRef image=(__bridge CGImageRef)snapshot.images[key];NSUInteger height=image?MAX((NSUInteger)1,(NSUInteger)ceil(CGImageGetHeight(image)/MAX((CGFloat)1,snapshot.metrics.cellHeight))):1;last=MAX(last,MIN(rows?rows-1:0,row+height-1));}
    return last;
}
- (BOOL)pointIsInSelectableContent:(NSPoint)local {
    NSInteger rawColumn=floor((local.x-self.config.padding-self.leadingOverlayInset)/MAX((CGFloat)1,_cellWidth)),rawRow=floor((local.y-self.config.padding-self.topContentInset)/MAX((CGFloat)1,_cellHeight));
    return rawColumn>=0&&rawColumn<(NSInteger)_cols&&rawRow>=0&&rawRow<(NSInteger)_rows&&(NSUInteger)rawRow<=[self lastSelectableRow];
}
- (void)sendMouseButton:(NSUInteger)button event:(NSEvent *)event release:(BOOL)release motion:(BOOL)motion {
    NSPoint local=[self convertPoint:event.locationInWindow fromView:nil],cell=[self cellForPoint:local];NSUInteger code=button+(motion?32:0);if(event.modifierFlags&NSEventModifierFlagShift)code+=4;if(event.modifierFlags&NSEventModifierFlagOption)code+=8;if(event.modifierFlags&NSEventModifierFlagControl)code+=16;NSUInteger x=_pixelMouse?(NSUInteger)MAX(1,floor(local.x)+1):(NSUInteger)cell.x+1,y=_pixelMouse?(NSUInteger)MAX(1,floor(local.y)+1):(NSUInteger)cell.y+1;
    if(motion&&_hasLastMouseMotion&&x==_lastMouseMotionX&&y==_lastMouseMotionY&&code==_lastMouseMotionCode)return;
    if(motion){_hasLastMouseMotion=YES;_lastMouseMotionX=x;_lastMouseMotionY=y;_lastMouseMotionCode=code;}else _hasLastMouseMotion=NO;
    if(_sgrMouse||_pixelMouse)[self sendString:[NSString stringWithFormat:@"\033[<%lu;%lu;%lu%c",(unsigned long)code,(unsigned long)x,(unsigned long)y,release?'m':'M']];
    else{NSUInteger legacyCode=release?((code&~(NSUInteger)3)|3):code;if(_urxvtMouse)[self sendString:[NSString stringWithFormat:@"\033[%lu;%lu;%luM",(unsigned long)(32+legacyCode),(unsigned long)x,(unsigned long)y]];
    else if(_utf8Mouse){uint8_t header[]={27,'[','M'};NSMutableData *sequence=[NSMutableData dataWithBytes:header length:sizeof(header)];uint32_t values[]={(uint32_t)(32+legacyCode),(uint32_t)(32+x),(uint32_t)(32+y)};for(NSUInteger i=0;i<3;i++){uint32_t value=MIN(values[i],(uint32_t)0x7FF);uint8_t encoded[2];if(value<0x80){encoded[0]=(uint8_t)value;[sequence appendBytes:encoded length:1];}else{encoded[0]=(uint8_t)(0xC0|(value>>6));encoded[1]=(uint8_t)(0x80|(value&0x3F));[sequence appendBytes:encoded length:2];}}[self sendBytes:sequence.bytes length:sequence.length];}
    else{uint8_t sequence[]={27,'[','M',(uint8_t)MIN(255,32+legacyCode),(uint8_t)MIN(255,32+x),(uint8_t)MIN(255,32+y)};[self sendBytes:sequence length:sizeof(sequence)];}}
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSMenu *menu=[NSMenu new];
    [menu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@""];
    [menu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@""];
    [menu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"Split Horizontal" action:@selector(splitHorizontal:) keyEquivalent:@""];
    [menu addItemWithTitle:@"Split Vertical" action:@selector(splitVertical:) keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"Search Scrollback" action:@selector(searchScrollback:) keyEquivalent:@""];
    [menu addItemWithTitle:@"Clear Terminal" action:@selector(clearTerminal:) keyEquivalent:@""];
    [menu addItemWithTitle:@"Reload Config" action:@selector(reloadConfig:) keyEquivalent:@""];
    for(NSMenuItem *item in menu.itemArray)item.target=self;
    return menu;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if([sender.draggingPasteboard.types containsObject:NSPasteboardTypeFileURL])return NSDragOperationCopy;
    return NSDragOperationNone;
}
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)sender {return [sender.draggingPasteboard.types containsObject:NSPasteboardTypeFileURL];}
- (BOOL)insertDroppedFileURLs:(NSArray<NSURL *> *)files {
    NSMutableArray<NSString *> *paths=[NSMutableArray array];
    for(NSURL *url in files)if(url.isFileURL&&url.path.length)[paths addObject:TShellQuotedPath(url.path)];
    if(!paths.count)return NO;
    NSString *text=[paths componentsJoinedByString:@" "];
    if(_bracketedPaste)[self sendString:[NSString stringWithFormat:@"\033[200~%@\033[201~",text]];else[self sendString:text];
    return YES;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSArray<NSURL *> *files=[sender.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
    if(self.focused)self.focused();if(!self.tiledRendering)[self.window makeFirstResponder:self];
    return [self insertDroppedFileURLs:files];
}
- (void)mouseDown:(NSEvent *)event {
    if(self.focused)self.focused();
    if(!self.tiledRendering)[self.window makeFirstResponder:self];
    if([self shouldForwardApplicationMouseWithModifiers:event.modifierFlags]){_applicationMouseButtonDown=YES;_applicationMouseButton=0;[self sendMouseButton:0 event:event release:NO motion:NO];return;}
    NSPoint local=[self convertPoint:event.locationInWindow fromView:nil];
    NSPoint cell=[self cellForPoint:local];if(self.config.oscIntegration&&_historyOffset==0&&(event.modifierFlags&NSEventModifierFlagCommand)){NSString *link=_linksByCell[[self linkKeyForX:(NSUInteger)cell.x y:(NSUInteger)cell.y]];NSURL *url=link.length?[NSURL URLWithString:link]:nil;if(url){[NSWorkspace.sharedWorkspace openURL:url];return;}}
    BOOL commandDrag=(event.modifierFlags&NSEventModifierFlagCommand)!=0;
    BOOL paddingDrag=local.y<=MAX(10,self.config.padding+self.topContentInset);
    if(self.tiledRendering&&(commandDrag||paddingDrag)&&self.tileDragBegan){_tileDragging=YES;_selecting=NO;_hasSelection=NO;self.tileDragBegan(self,event);return;}
    if(![self pointIsInSelectableContent:local]){_selecting=NO;_hasSelection=NO;[self setNeedsDisplay:YES];return;}
    NSPoint selectionCell=[self cellForPoint:local];selectionCell.y=[self documentRowForVisibleRow:(NSInteger)selectionCell.y];_selectionStart=_selectionEnd=selectionCell;_selecting=YES;_hasSelection=NO;[self setNeedsDisplay:YES];
}
- (BOOL)shouldForwardApplicationMouseWithModifiers:(NSEventModifierFlags)modifiers {
    // A child that explicitly enables a terminal mouse mode owns ordinary mouse
    // input. Shift is the conventional local-selection/context-menu escape hatch,
    // while Command remains reserved for Termatica links and tiled-pane dragging.
    return _mouseTrackingMode&&!(modifiers&(NSEventModifierFlagShift|NSEventModifierFlagCommand));
}
- (void)mouseDragged:(NSEvent *)event {if(_mouseTrackingMode>=1002&&_applicationMouseButtonDown){[self sendMouseButton:_applicationMouseButton event:event release:NO motion:YES];return;}if(_tileDragging){if(self.tileDragMoved)self.tileDragMoved(self,event);return;}if(!_selecting)return;NSPoint cell=[self cellForPoint:[self convertPoint:event.locationInWindow fromView:nil]];cell.y=[self documentRowForVisibleRow:(NSInteger)cell.y];_selectionEnd=cell;_hasSelection=YES;[self setNeedsDisplay:YES];}
- (void)mouseUp:(NSEvent *)event {if(_applicationMouseButtonDown&&_applicationMouseButton==0){if(_mouseTrackingMode!=9)[self sendMouseButton:0 event:event release:YES motion:NO];_applicationMouseButtonDown=NO;return;}if(_tileDragging){_tileDragging=NO;if(self.tileDragEnded)self.tileDragEnded(self,event);return;}_selecting=NO;}
- (NSUInteger)terminalButtonForEvent:(NSEvent *)event {if(event.buttonNumber==1)return 2;if(event.type==NSEventTypeOtherMouseDown||event.type==NSEventTypeOtherMouseDragged||event.type==NSEventTypeOtherMouseUp){if(event.buttonNumber<=2)return 1;}NSUInteger extra=(NSUInteger)MAX(0,event.buttonNumber-3);return 128+MIN((NSUInteger)3,extra);}
- (void)rightMouseDown:(NSEvent *)event {if([self shouldForwardApplicationMouseWithModifiers:event.modifierFlags]){_applicationMouseButtonDown=YES;_applicationMouseButton=2;[self sendMouseButton:2 event:event release:NO motion:NO];return;}[super rightMouseDown:event];}
- (void)rightMouseDragged:(NSEvent *)event {if(_mouseTrackingMode>=1002&&_applicationMouseButtonDown&&_applicationMouseButton==2){[self sendMouseButton:2 event:event release:NO motion:YES];return;}[super rightMouseDragged:event];}
- (void)rightMouseUp:(NSEvent *)event {if(_applicationMouseButtonDown&&_applicationMouseButton==2){if(_mouseTrackingMode!=9)[self sendMouseButton:2 event:event release:YES motion:NO];_applicationMouseButtonDown=NO;return;}[super rightMouseUp:event];}
- (void)otherMouseDown:(NSEvent *)event {if([self shouldForwardApplicationMouseWithModifiers:event.modifierFlags]){NSUInteger button=[self terminalButtonForEvent:event];_applicationMouseButtonDown=YES;_applicationMouseButton=button;[self sendMouseButton:button event:event release:NO motion:NO];return;}[super otherMouseDown:event];}
- (void)otherMouseDragged:(NSEvent *)event {if(_mouseTrackingMode>=1002&&_applicationMouseButtonDown){[self sendMouseButton:_applicationMouseButton event:event release:NO motion:YES];return;}[super otherMouseDragged:event];}
- (void)otherMouseUp:(NSEvent *)event {if(_applicationMouseButtonDown){if(_mouseTrackingMode!=9)[self sendMouseButton:_applicationMouseButton event:event release:YES motion:NO];_applicationMouseButtonDown=NO;return;}[super otherMouseUp:event];}
- (void)mouseMoved:(NSEvent *)event {if(_mouseTrackingMode==1003&&[self shouldForwardApplicationMouseWithModifiers:event.modifierFlags]){[self sendMouseButton:3 event:event release:NO motion:YES];return;}[super mouseMoved:event];}
- (void)updateTrackingAreas {[super updateTrackingAreas];if(_terminalMouseTrackingArea)[self removeTrackingArea:_terminalMouseTrackingArea];_terminalMouseTrackingArea=[[NSTrackingArea alloc]initWithRect:self.bounds options:NSTrackingMouseMoved|NSTrackingActiveInKeyWindow|NSTrackingInVisibleRect owner:self userInfo:nil];[self addTrackingArea:_terminalMouseTrackingArea];}
- (void)scrollByLines:(NSInteger)lines {
    @synchronized(self) {
    if(!lines)return;
    _bulkFrames=0;
    if(_displayScheduled){
        _refreshTicket++;
        _displayScheduled=_refreshBlocked=_urgentFramePending=NO;
        [self refreshTextView];
    }
    NSInteger previous=_historyOffset;_historyOffset=MAX(0,MIN((NSInteger)_historyCount,_historyOffset+lines));if(previous!=_historyOffset){[self markAllDamage];TLog(@"scrollback %ld/%lu",(long)_historyOffset,(unsigned long)_historyCount);[self setNeedsDisplay:YES];}
    }
}
- (void)jumpToPromptDirection:(NSInteger)direction {
    @synchronized(self){if(!_commandMarks.count)return;NSInteger current=(NSInteger)_historyCount-_historyOffset,target=NSNotFound;if(direction<0){for(NSDictionary *mark in _commandMarks){if(![mark[@"mark"] isEqual:@"A"])continue;NSInteger row=[mark[@"row"] integerValue];if(row<current&&(target==NSNotFound||row>target))target=row;}}else{for(NSDictionary *mark in _commandMarks){if(![mark[@"mark"] isEqual:@"A"])continue;NSInteger row=[mark[@"row"] integerValue];if(row>current&&(target==NSNotFound||row<target))target=row;}}if(target!=NSNotFound){_historyOffset=MAX(0,MIN((NSInteger)_historyCount,(NSInteger)_historyCount-target));[self markAllDamage];[self setNeedsDisplay:YES];}}
}
- (void)routeWheelLines:(NSInteger)lines event:(NSEvent *)event modifierFlags:(NSEventModifierFlags)modifiers {
    BOOL shift=(modifiers&NSEventModifierFlagShift)!=0;
    // Wheel reporting is independent from click reporting. Mouse-aware TUIs such as
    // Codex can remain on the primary screen and still require button 64/65 wheel
    // reports. Keep ordinary clicks native, but forward wheels whenever the child
    // explicitly enabled a mouse mode. Shift-wheel is the local-history escape hatch.
    if(_mouseTrackingMode>=1000&&!shift){
        NSUInteger button=lines>0?64:65,events=MIN((NSInteger)8,labs(lines));
        for(NSUInteger i=0;i<events;i++)[self sendMouseButton:button event:event release:NO motion:NO];
        return;
    }
    // Codex writes finalized chat rows into terminal scrollback while keeping its
    // composer in a lower inline viewport. Scroll that native history locally and
    // never synthesize Ctrl-T, which replaces the composer with a transcript pager.
    if(_inlineViewportMode&&!shift){
        [self scrollByLines:lines];return;
    }
    // Some full-screen CLIs, including Codex, use the alternate screen but do not
    // advertise DEC 1007 alternate-scroll. Keep wheel navigation working there.
    if(_alternateScreen&&!shift){NSString *sequence=lines>0?(_applicationCursorKeys?@"\033OA":@"\033[A"):(_applicationCursorKeys?@"\033OB":@"\033[B");for(NSInteger i=0;i<MIN((NSInteger)32,labs(lines));i++)[self sendString:sequence];return;}
    [self scrollByLines:lines];
}
- (void)scrollWheel:(NSEvent *)event {
    CGFloat raw=event.scrollingDeltaY;if(fabs(raw)<0.001)raw=event.deltaY;NSInteger lines=0;
    if(event.hasPreciseScrollingDeltas){BOOL began=(event.phase&NSEventPhaseBegan)||(event.momentumPhase&NSEventPhaseBegan);lines=TAccumulatePreciseScroll(raw,_cellHeight,began,&_scrollAccumulator);if(!lines&&(event.phase&(NSEventPhaseEnded|NSEventPhaseCancelled))&&fabs(_scrollAccumulator)>=0.12){lines=_scrollAccumulator>0?1:-1;_scrollAccumulator=0;}}
    else{lines=(NSInteger)llround(raw*3.0);if(!lines&&raw!=0)lines=raw>0?1:-1;}
    lines=MAX(-24,MIN(24,lines));
    if(!lines)return;
    TLog(@"wheel delta %.2f -> %ld lines history %ld/%lu alt %d mouse %lu",raw,(long)lines,(long)_historyOffset,(unsigned long)_historyCount,_alternateScreen,(unsigned long)_mouseTrackingMode);
    [self routeWheelLines:lines event:event modifierFlags:event.modifierFlags];
}
- (NSString *)selectedText {
    @synchronized(self) {
    if(!_hasSelection)return @"";NSInteger a=(NSInteger)_selectionStart.y*(NSInteger)_cols+(NSInteger)_selectionStart.x,b=(NSInteger)_selectionEnd.y*(NSInteger)_cols+(NSInteger)_selectionEnd.x;if(a>b){NSInteger t=a;a=b;b=t;}NSMutableString *s=[NSMutableString string];NSInteger firstRow=a/(NSInteger)_cols,lastRow=b/(NSInteger)_cols;for(NSInteger y=firstRow;y<=lastRow;y++){NSData *hold=nil;const TCell *line=[self lineAtDocumentIndex:y temporary:&hold];NSInteger x0=y==firstRow?a%(NSInteger)_cols:0,x1=y==lastRow?b%(NSInteger)_cols:(NSInteger)_cols-1;NSMutableString *row=[NSMutableString string];for(NSInteger x=x0;x<=x1;x++)if(!line||!(line[x].flags&TContinuation))[row appendString:[self stringForCodepoint:line?line[x].ch:' ']];while([row hasSuffix:@" "])[row deleteCharactersInRange:NSMakeRange(row.length-1,1)];[s appendString:row];if(y<lastRow)[s appendString:@"\n"];}return s;
    }
}
- (NSString *)visibleText {@synchronized(self){NSMutableArray *lines=[NSMutableArray array];for(NSUInteger y=0;y<_rows;y++){NSData *hold=nil;const TCell *line=[self lineAtVisibleIndex:(NSInteger)y temporary:&hold];NSMutableString *row=[NSMutableString string];for(NSUInteger x=0;x<_cols;x++)if(!line||!(line[x].flags&TContinuation))[row appendString:[self stringForCodepoint:line?line[x].ch:' ']];while([row hasSuffix:@" "])[row deleteCharactersInRange:NSMakeRange(row.length-1,1)];[lines addObject:row];}while(lines.count&&[lines.lastObject length]==0)[lines removeLastObject];return [lines componentsJoinedByString:@"\n"];}}
- (void)copy:(id)sender {NSString *s=[self selectedText];if(s.length){[NSPasteboard.generalPasteboard clearContents];[NSPasteboard.generalPasteboard setString:s forType:NSPasteboardTypeString];}}
- (void)paste:(id)sender {
    NSString *s=[NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];if(!s.length)return;BOOL multiline=[s rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location!=NSNotFound,unsafe=multiline&&(!_bracketedPaste||[s hasSuffix:@"\n"]||[s hasSuffix:@"\r"]||[s rangeOfString:@"\033"].location!=NSNotFound);
    if(self.config.pasteProtection&&unsafe){NSAlert *alert=[NSAlert new];alert.messageText=@"Paste commands into the terminal?";alert.informativeText=[NSString stringWithFormat:@"This paste contains %lu characters and can execute more than one line.",(unsigned long)s.length];[alert addButtonWithTitle:@"Paste"];[alert addButtonWithTitle:@"Cancel"];alert.alertStyle=NSAlertStyleWarning;if([alert runModal]!=NSAlertFirstButtonReturn)return;}
    if(_bracketedPaste)[self sendString:[NSString stringWithFormat:@"\033[200~%@\033[201~",s]];else[self sendString:s];
}
- (void)selectAll:(id)sender {_selectionStart=NSMakePoint(0,[self documentRowForVisibleRow:0]);_selectionEnd=NSMakePoint(_cols-1,[self documentRowForVisibleRow:(NSInteger)_rows-1]);_hasSelection=YES;[self setNeedsDisplay:YES];}
- (uint32_t)firstScalar:(NSString *)value {if(!value.length)return 0;NSData *data=[value dataUsingEncoding:NSUTF32LittleEndianStringEncoding];uint32_t scalar=0;if(data.length>=4)memcpy(&scalar,data.bytes,4);return scalar;}
- (uint32_t)kittyCodeForKey:(unsigned short)key {
    switch(key){case 53:return 27;case 36:case 76:return 13;case 48:return 9;case 51:return 127;case 114:return 57348;case 117:return 57349;case 123:return 57350;case 124:return 57351;case 126:return 57352;case 125:return 57353;case 116:return 57354;case 121:return 57355;case 115:return 57356;case 119:return 57357;case 122:return 57364;case 120:return 57365;case 99:return 57366;case 118:return 57367;case 96:return 57368;case 97:return 57369;case 98:return 57370;case 100:return 57371;case 101:return 57372;case 109:return 57373;case 103:return 57374;case 111:return 57375;default:return 0;}
}
- (NSInteger)kittyModifierForFlags:(NSEventModifierFlags)flags {
    NSEventModifierFlags mods=flags&NSEventModifierFlagDeviceIndependentFlagsMask;NSUInteger value=0;if(mods&NSEventModifierFlagShift)value|=1;if(mods&NSEventModifierFlagOption)value|=2;if(mods&NSEventModifierFlagControl)value|=4;if(mods&NSEventModifierFlagCommand)value|=8;if(mods&NSEventModifierFlagCapsLock)value|=64;return (NSInteger)value+1;
}
- (NSString *)kittyTextCodepoints:(NSString *)text {
    NSData *data=[text dataUsingEncoding:NSUTF32LittleEndianStringEncoding];const uint32_t *values=data.bytes;NSMutableArray<NSString *> *parts=[NSMutableArray array];for(NSUInteger index=0;index<data.length/4;index++){uint32_t value=values[index];if(value>=32&&!(value>=127&&value<=159))[parts addObject:[NSString stringWithFormat:@"%u",value]];}return [parts componentsJoinedByString:@":"];
}
- (NSString *)kittySequenceForEvent:(NSEvent *)event eventType:(NSUInteger)eventType code:(uint32_t)forcedCode {
    uint32_t code=forcedCode?:[self kittyCodeForKey:event.keyCode];if(!code)code=[self firstScalar:event.charactersIgnoringModifiers.lowercaseString];if(!code&&event.characters.length)code=[self firstScalar:event.characters];
    NSMutableString *key=[NSMutableString stringWithFormat:@"%u",code];NSEventModifierFlags mods=event.modifierFlags&NSEventModifierFlagDeviceIndependentFlagsMask;
    if((_kittyKeyboardFlags&4)&&(mods&NSEventModifierFlagShift)){uint32_t shifted=[self firstScalar:event.characters];if(shifted&&shifted!=code)[key appendFormat:@":%u",shifted];}
    NSInteger modifier=[self kittyModifierForFlags:event.modifierFlags];NSMutableString *sequence=[NSMutableString stringWithFormat:@"\033[%@;%ld",key,(long)modifier];if((_kittyKeyboardFlags&2)&&eventType!=1)[sequence appendFormat:@":%lu",(unsigned long)eventType];
    if((_kittyKeyboardFlags&8)&&(_kittyKeyboardFlags&16)&&eventType!=3){NSString *text=[self kittyTextCodepoints:event.characters];if(text.length)[sequence appendFormat:@";%@",text];}
    [sequence appendString:@"u"];return sequence;
}
- (NSString *)functionalKeySequenceForKeyCode:(unsigned short)key modifier:(NSInteger)modifier {
    unichar final=0;NSInteger number=0;
    switch(key){case 123:final='D';break;case 124:final='C';break;case 125:final='B';break;case 126:final='A';break;case 115:final='H';break;case 119:final='F';break;case 122:final='P';break;case 120:final='Q';break;case 99:final='R';break;case 118:final='S';break;case 114:number=2;break;case 117:number=3;break;case 116:number=5;break;case 121:number=6;break;case 96:number=15;break;case 97:number=17;break;case 98:number=18;break;case 100:number=19;break;case 101:number=20;break;case 109:number=21;break;case 103:number=23;break;case 111:number=24;break;default:return nil;}
    if(_kittyKeyboardFlags){if(final)return [NSString stringWithFormat:@"\033[1;%ld%C",(long)modifier,final];return [NSString stringWithFormat:@"\033[%ld;%ld~",(long)number,(long)modifier];}
    if(final){if(modifier>1)return [NSString stringWithFormat:@"\033[1;%ld%C",(long)modifier,final];if(_applicationCursorKeys&&(key==123||key==124||key==125||key==126||key==115||key==119||key==122||key==120||key==99||key==118))return [NSString stringWithFormat:@"\033O%C",final];return [NSString stringWithFormat:@"\033[%C",final];}
    return modifier>1?[NSString stringWithFormat:@"\033[%ld;%ld~",(long)number,(long)modifier]:[NSString stringWithFormat:@"\033[%ld~",(long)number];
}
- (BOOL)hasPendingKeybindingCapture {return _keybindingCaptureToken.length>0;}
- (BOOL)captureKeybindingEvent:(NSEvent *)event {
    if(!_keybindingCaptureToken.length)return NO;NSString *token=_keybindingCaptureToken;_keybindingCaptureToken=nil;NSString *shortcut=TShortcutForEvent(event);if([shortcut isEqual:@"escape"])shortcut=@"";[self sendString:[NSString stringWithFormat:@"TERMATICABIND:VALUE:%@:%@\n",token,shortcut?:@""]];return YES;
}
- (void)setHidden:(BOOL)hidden {
    BOOL changed=self.hidden!=hidden;
    [super setHidden:hidden];
    @synchronized(self){_backgroundHidden=hidden;}
    if(changed&&_presentationReady){
        [self startCursorBlink];
        if(!hidden){@synchronized(self){[self markAllDamage];}[self refreshTextView];}
    }
}
- (void)startCursorBlink {
    if(!NSThread.isMainThread){dispatch_async(dispatch_get_main_queue(),^{[self startCursorBlink];});return;}
    [self configureBlinkForVisibleWindow:self.window.isKeyWindow&&(self.window.occlusionState&NSWindowOcclusionStateVisible)!=0];
}
- (void)configureBlinkForVisibleWindow:(BOOL)visible {
    if(_blinkTimer){dispatch_source_cancel(_blinkTimer);_blinkTimer=nil;}
    _cursorBlinkVisible=YES;
    if(!_cursorBlink||_systemReduceMotion||self.hidden||!self.activeTerminal||!visible)return;
    _blinkTimer=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_main_queue());
    dispatch_source_set_timer(_blinkTimer,dispatch_time(DISPATCH_TIME_NOW,530*NSEC_PER_MSEC),530*NSEC_PER_MSEC,50*NSEC_PER_MSEC);
    __weak typeof(self) weakSelf=self;
    dispatch_source_set_event_handler(_blinkTimer,^{__strong typeof(weakSelf) self=weakSelf;if(!self)return;self->_cursorBlinkVisible=!self->_cursorBlinkVisible;[self invalidateCursorPresentation];});
    dispatch_resume(_blinkTimer);
}
- (void)keyDown:(NSEvent *)e {
    _inputTime=CACurrentMediaTime();
    @synchronized(self){_refreshBlocked=NO;}
    if(_cursorBlink&&!_cursorBlinkVisible){_cursorBlinkVisible=YES;[self invalidateCursorPresentation];}
    [self updateSecureKeyboardInput];
    if(_searchActive){if(e.keyCode==36||e.keyCode==76){[self navigateSearch:(e.modifierFlags&NSEventModifierFlagShift)?-1:1];return;}if(e.keyCode==53){[self closeSearch];return;}}
    if(e.modifierFlags&NSEventModifierFlagCommand){if((e.modifierFlags&NSEventModifierFlagShift)&&[e.charactersIgnoringModifiers.lowercaseString isEqual:@"f"]){[self searchScrollback];return;}if((e.modifierFlags&NSEventModifierFlagShift)&&[e.charactersIgnoringModifiers.lowercaseString isEqual:@"d"]){void(^cb)(void)=self.verticalSplitShortcut;if(cb)cb();return;}if([e.charactersIgnoringModifiers.lowercaseString isEqual:@"d"]){void(^cb)(void)=self.splitShortcut;if(cb)cb();return;}if([e.charactersIgnoringModifiers.lowercaseString isEqual:@"]"]){void(^cb)(void)=self.nextSplitShortcut;if(cb)cb();return;}if([e.charactersIgnoringModifiers.lowercaseString isEqual:@"["]){void(^cb)(void)=self.prevSplitShortcut;if(cb)cb();return;}[super keyDown:e];return;}
    NSString *s=nil; unsigned short k=e.keyCode;NSEventModifierFlags mods=e.modifierFlags&NSEventModifierFlagDeviceIndependentFlagsMask;NSInteger modifier=[self kittyModifierForFlags:mods];NSUInteger eventType=e.isARepeat&&(_kittyKeyboardFlags&2)?2:1;
    if((mods&NSEventModifierFlagShift)&&!(mods&(NSEventModifierFlagCommand|NSEventModifierFlagOption|NSEventModifierFlagControl))){if(k==116){[self scrollByLines:MAX(1,(NSInteger)_rows-1)];return;}if(k==121){[self scrollByLines:-MAX(1,(NSInteger)_rows-1)];return;}if(k==115){[self scrollByLines:(NSInteger)_historyCount];return;}if(k==119){[self scrollByLines:-(NSInteger)_historyCount];return;}}
    if(_historyOffset){_historyOffset=0;[self setNeedsDisplay:YES];}
    if(_kittyKeyboardFlags&8){[self sendString:[self kittySequenceForEvent:e eventType:eventType code:0]];[self clearSelectionAfterInput];return;}
    if((_kittyKeyboardFlags&1)&&(k==53||(mods&(NSEventModifierFlagOption|NSEventModifierFlagControl)))){[self sendString:[self kittySequenceForEvent:e eventType:eventType code:0]];[self clearSelectionAfterInput];return;}
    if(_modifyOtherKeys>=2&&modifier>1){uint32_t code=[self firstScalar:e.charactersIgnoringModifiers];if(code&&code>=32){[self sendString:[NSString stringWithFormat:@"\033[27;%ld;%u~",(long)modifier,code]];[self clearSelectionAfterInput];return;}}
    if(mods==NSEventModifierFlagOption){if(k==123)s=@"\033b";else if(k==124)s=@"\033f";else if(k==51)s=@"\033\x7f";}
    NSString *functional=s?nil:[self functionalKeySequenceForKeyCode:k modifier:modifier];if(functional){[self sendString:functional];[self clearSelectionAfterInput];return;}
    if(!s&&(k==36||k==76))s=@"\r";else if(!s&&k==51)s=@"\x7f";else if(!s&&k==53)s=@"\x1b";else if(!s&&k==48)s=(mods&NSEventModifierFlagShift)?@"\x1b[Z":@"\t";
    else if(!s&&(mods&NSEventModifierFlagControl)){NSString *c=e.charactersIgnoringModifiers.lowercaseString;if(c.length){unichar ch=[c characterAtIndex:0];uint8_t b=0;if(ch>='a'&&ch<='z')b=(uint8_t)(ch-'a'+1);else if(ch==' '||ch=='@')b=0;else if(ch=='[')b=27;else if(ch=='\\')b=28;else if(ch==']')b=29;else if(ch=='^')b=30;else if(ch=='_')b=31;else if(ch=='?')b=127;else b=255;if(b!=255){[self sendBytes:&b length:1];return;}}}
    else if(!s&&!(mods&(NSEventModifierFlagCommand|NSEventModifierFlagControl|NSEventModifierFlagOption))){[self interpretKeyEvents:@[e]];return;}
    else if(!s){s=(mods&NSEventModifierFlagOption)?e.charactersIgnoringModifiers:e.characters;if((mods&NSEventModifierFlagOption)&&s.length)s=[@"\x1b" stringByAppendingString:s];}
    if(s.length)[self sendString:s];[self clearSelectionAfterInput];
}
- (void)keyUp:(NSEvent *)e {
    if(!(_kittyKeyboardFlags&2))return;NSEventModifierFlags mods=e.modifierFlags&NSEventModifierFlagDeviceIndependentFlagsMask;uint32_t functional=[self kittyCodeForKey:e.keyCode];BOOL c0=e.keyCode==36||e.keyCode==76||e.keyCode==48||e.keyCode==51;if(!(_kittyKeyboardFlags&8)&&(c0||(!functional&&!((_kittyKeyboardFlags&1)&&(e.keyCode==53||(mods&(NSEventModifierFlagOption|NSEventModifierFlagControl)))))))return;[self sendString:[self kittySequenceForEvent:e eventType:3 code:functional]];
}
- (void)flagsChanged:(NSEvent *)e {
    NSEventModifierFlags current=e.modifierFlags&NSEventModifierFlagDeviceIndependentFlagsMask;if(!(_kittyKeyboardFlags&8)){[super flagsChanged:e];return;}uint32_t code=0;NSEventModifierFlags flag=0;switch(e.keyCode){case 56:code=57441;flag=NSEventModifierFlagShift;break;case 60:code=57447;flag=NSEventModifierFlagShift;break;case 59:code=57442;flag=NSEventModifierFlagControl;break;case 62:code=57448;flag=NSEventModifierFlagControl;break;case 58:code=57443;flag=NSEventModifierFlagOption;break;case 61:code=57449;flag=NSEventModifierFlagOption;break;case 55:code=57444;flag=NSEventModifierFlagCommand;break;case 54:code=57450;flag=NSEventModifierFlagCommand;break;case 57:code=57358;flag=NSEventModifierFlagCapsLock;break;default:[super flagsChanged:e];return;}NSUInteger eventType=(current&flag)?1:3;[self sendString:[self kittySequenceForEvent:e eventType:eventType code:code]];
}
- (NSString *)workingDirectory {
    if (_pid > 0) {
        struct proc_vnodepathinfo info;
        int size = proc_pidinfo(_pid, PROC_PIDVNODEPATHINFO, 0, &info, sizeof(info));
        if (size == sizeof(info) && info.pvi_cdir.vip_path[0])
            return [NSString stringWithUTF8String:info.pvi_cdir.vip_path];
    }
    return self.launchDirectory.length?self.launchDirectory:NSFileManager.defaultManager.currentDirectoryPath;
}
- (NSDictionary *)diagnosticState {
    @synchronized(self){return @{
      @"history":@(_historyCount),@"offset":@(_historyOffset),@"cursorX":@(_cursorX),@"cursorY":@(_cursorY),
      @"activeTerminal":@(self.activeTerminal),@"firstResponder":@(self.window.firstResponder==self),@"displayCursorVisible":@(_displaySnapshot.cursorVisible),@"blinkRunning":@(_blinkTimer!=nil),@"cursorBlinkPhase":@(_cursorBlinkVisible),@"compositedCursorVisible":@(_displaySnapshot.cursorVisible),@"compositedCursorFrame":NSStringFromRect(TCursorRect(_displaySnapshot)),@"appKitCursorTransitions":@(_appKitCursorTransitionCount),@"intelCursorOverlayVisible":@(_intelCursorOverlay&&!_intelCursorOverlay.hidden),@"intelCursorOverlayFrame":NSStringFromRect(_intelCursorOverlay.frame),@"intelCursorOverlayUpdates":@(_intelCursorOverlayUpdates),
      @"alternate":@(_alternateScreen),@"inlineViewport":@(_inlineViewportMode),@"inlineViewportTop":@(_inlineViewportTop),@"synchronizedUpdates":@(_synchronizedUpdates),
      @"selecting":@(_selecting),@"selection":@(_hasSelection),@"rows":@(_rows),@"columns":@(_cols),@"mouseMode":@(_mouseTrackingMode),
      @"mouseEncoding":_pixelMouse?@"pixel-sgr":(_sgrMouse?@"sgr":(_urxvtMouse?@"urxvt":(_utf8Mouse?@"utf8":@"legacy"))),
      @"requestedRenderer":_requestedRenderer?:self.config.renderer?:@"appkit",@"renderer":_renderBackend.name?:@"none",@"renderGeneration":@(_renderBackend.lastPresentedGeneration),
      @"metalFailed":@(_metalFailed),@"metalQuarantined":@(_metalFailed),@"metalRetryAvailable":@(_metalFailed&&[(_requestedRenderer?:self.config.renderer) isEqual:@"metal"]),@"metalRetryRequiresExplicitAction":@(_metalFailed),@"metalFailureCount":@(_metalFailureCount),
      @"metalQuarantineBypassCount":@(_metalQuarantineBypassCount),@"metalRetryAttemptCount":@(_metalRetryAttemptCount),@"metalSuccessfulRetryCount":@(_metalSuccessfulRetryCount),@"lastMetalFailureStage":_lastMetalFailureStage?:@"none",@"secondsSinceMetalFailure":@(_lastMetalFailureAt>0?MAX(0,CFAbsoluteTimeGetCurrent()-_lastMetalFailureAt):-1),@"secondsSinceMetalRetry":@(_lastMetalRetryAt>0?MAX(0,CFAbsoluteTimeGetCurrent()-_lastMetalRetryAt):-1),
      @"presentationRecoveryCount":@(_presentationRecoveryCount),@"presentationRecoveryReasons":_presentationRecoveryReasons.copy?:@{},@"observedScreenChangeCount":@(_observedScreenChangeCount),@"observedBackingScaleChangeCount":@(_observedBackingScaleChangeCount),@"lastPresentationRecovery":_lastPresentationRecovery?:@"none",@"secondsSincePresentationRecovery":@(_lastPresentationRecoveryAt>0?MAX(0,CFAbsoluteTimeGetCurrent()-_lastPresentationRecoveryAt):-1),
      @"metalFrameChecksum":@(_metalBackend.lastFrameChecksum),@"metalFrameVaried":@(_metalBackend.lastFrameVariedPixels),@"rendererSurfaceHidden":@(_metalBackend?_metalBackend.presentationLayer.hidden:NO),@"snapshotBuildMs":@(_lastSnapshotBuildMilliseconds),
      @"metalSnapshotWaitMs":@(_metalBackend.lastSnapshotWaitMilliseconds),@"metalCPUEncodeMs":@(_metalBackend.lastCPUEncodeMilliseconds),@"metalGPUExecutionMs":@(_metalBackend.lastGPUExecutionMilliseconds),
      @"metalGPUCompletionMs":@(_metalBackend.lastGPUCompletionMilliseconds),@"metalPresentIntervalMs":@(_metalBackend.lastPresentIntervalMilliseconds)
    };}
}
- (void)renderImage:(CGImageRef)image atRow:(NSUInteger)row col:(NSUInteger)col width:(NSUInteger)w height:(NSUInteger)h scale:(BOOL)doScale {
    if(!image)return;
    CGImageRef stored=CGImageRetain(image);NSUInteger srcW=CGImageGetWidth(stored),srcH=CGImageGetHeight(stored);
    if(doScale){NSUInteger maxW=_cols*_cellWidth,maxH=_rows*_cellHeight;if(srcW>maxW||srcH>maxH){CGFloat sc=MIN((CGFloat)maxW/srcW,(CGFloat)maxH/srcH);srcW=MAX(1,(NSUInteger)(srcW*sc));srcH=MAX(1,(NSUInteger)(srcH*sc));CGColorSpaceRef cs=CGColorSpaceCreateDeviceRGB();CGContextRef ctx=cs?CGBitmapContextCreate(NULL,srcW,srcH,8,srcW*4,cs,(CGBitmapInfo)kCGImageAlphaPremultipliedLast):NULL;if(ctx){CGContextSetRGBFillColor(ctx,0,0,0,0);CGContextFillRect(ctx,CGRectMake(0,0,srcW,srcH));CGContextDrawImage(ctx,CGRectMake(0,0,srcW,srcH),stored);CGImageRef scaled=CGBitmapContextCreateImage(ctx);if(scaled){CGImageRelease(stored);stored=scaled;}CGContextRelease(ctx);}if(cs)CGColorSpaceRelease(cs);}}
    NSNumber *key=@((row<<16)|col);_inlineImages[key]=CFBridgingRelease(stored);
    NSUInteger cellsW=MAX(1,(srcW+_cellWidth-1)/_cellWidth),cellsH=MAX(1,(srcH+_cellHeight-1)/_cellHeight);
    [self markDamageX:col y:row width:cellsW height:cellsH];[self refreshTextView];
}
- (void)deleteImageWithID:(NSString *)imageID {if(imageID){NSNumber *posKey=_kittyImageIDs[imageID];if(posKey)[_inlineImages removeObjectForKey:posKey];[_kittyImageIDs removeObjectForKey:imageID];[_kittyStoredImages removeObjectForKey:imageID];[_kittyPendingImages removeObjectForKey:imageID];[_animatedImages removeObjectForKey:imageID];[self setNeedsDisplay:YES];}else{[_inlineImages removeAllObjects];[_kittyImageIDs removeAllObjects];[_kittyStoredImages removeAllObjects];[_kittyPendingImages removeAllObjects];[_animatedImages removeAllObjects];[self setNeedsDisplay:YES];}}
- (void)waitForImageOperations {if(_imageQueue)dispatch_sync(_imageQueue,^{});if(_parseQueue)dispatch_sync(_parseQueue,^{});}
- (void)queryImageWithID:(NSString *)imageID {[self sendString:[NSString stringWithFormat:@"\033_Gi=%@,s=%lu,v=%lu,C=1;\033\\",imageID?:@"",(unsigned long)(_cols*_cellWidth),(unsigned long)(_rows*_cellHeight)]];}
- (void)parseSixel:(NSString *)data {
    NSUInteger cursorRow=_cursorY,cursorCol=_cursorX;NSUInteger maxWidth=_cols*_cellWidth,maxHeight=_rows*_cellHeight;if(maxWidth>4096)maxWidth=4096;if(maxHeight>4096)maxHeight=4096;
    uint32_t colors[1024]={0};colors[0]=0x000000;colors[1]=0xFFFFFF;int currentColor=0;NSUInteger sixelWidth=0,sixelHeight=0,x=0,band=0;
    NSUInteger pixelBufSize=maxWidth*maxHeight;uint8_t *pixels=calloc(pixelBufSize,4);if(!pixels)return;memset(pixels,0,pixelBufSize*4);
    for(NSUInteger i=1;i<data.length;i++){unichar ch=[data characterAtIndex:i];
        if(ch=='!'){NSUInteger rc=0;i++;while(i<data.length&&[data characterAtIndex:i]>='0'&&[data characterAtIndex:i]<='9'){rc=rc*10+[data characterAtIndex:i]-'0';i++;}if(!rc)rc=1;if(i+1<data.length){unichar sc=[data characterAtIndex:i+1];if(sc>=0x3f&&sc<=0x7e){int bits=sc-0x3f;for(NSUInteger r=0;r<rc;r++){for(int b=0;b<6;b++){if(bits&(1<<b)){NSUInteger px=x,py=band*6+b;if(px<maxWidth&&py<maxHeight){uint8_t *p=pixels+(py*maxWidth+px)*4;p[0]=(colors[currentColor]>>16)&0xFF;p[1]=(colors[currentColor]>>8)&0xFF;p[2]=colors[currentColor]&0xFF;p[3]=0xFF;}}x++;}}i++;}}continue;}
        if(ch=='#'){int reg=0;i++;BOOL isDef=NO;while(i<data.length&&[data characterAtIndex:i]>='0'&&[data characterAtIndex:i]<='9'){reg=reg*10+[data characterAtIndex:i]-'0';i++;}if(i<data.length&&[data characterAtIndex:i]==';'){isDef=YES;i++;}if(isDef&&i<data.length){int colorType=2;i++;if(i<data.length&&([data characterAtIndex:i]=='1'||[data characterAtIndex:i]=='2'||[data characterAtIndex:i]=='3')){colorType=[data characterAtIndex:i]-'0';i++;}while(i<data.length&&[data characterAtIndex:i]==';')i++;int v1=0,v2=0,v3=0;while(i<data.length&&[data characterAtIndex:i]>='0'&&[data characterAtIndex:i]<='9'){v1=v1*10+[data characterAtIndex:i]-'0';i++;}if(i<data.length&&[data characterAtIndex:i]==';'){i++;while(i<data.length&&[data characterAtIndex:i]>='0'&&[data characterAtIndex:i]<='9'){v2=v2*10+[data characterAtIndex:i]-'0';i++;}}if(i<data.length&&[data characterAtIndex:i]==';'){i++;while(i<data.length&&[data characterAtIndex:i]>='0'&&[data characterAtIndex:i]<='9'){v3=v3*10+[data characterAtIndex:i]-'0';i++;}}uint32_t r,g,b;if(colorType==1){double hh=v1/360.0,s=v2/100.0,l=v3/100.0;double c=(1-fabs(2*l-1))*s;double x2=c*(1-fabs(fmod(hh*6.0,2.0)-1.0));double m=l-c/2;double r1,g1,b1;if(hh<1.0/6.0){r1=c;g1=x2;b1=0;}else if(hh<2.0/6.0){r1=x2;g1=c;b1=0;}else if(hh<3.0/6.0){r1=0;g1=c;b1=x2;}else if(hh<4.0/6.0){r1=0;g1=x2;b1=c;}else if(hh<5.0/6.0){r1=x2;g1=0;b1=c;}else{r1=c;g1=0;b1=x2;}r=(uint32_t)((r1+m)*255);g=(uint32_t)((g1+m)*255);b=(uint32_t)((b1+m)*255);}else{r=(uint32_t)(v1*255/100);g=(uint32_t)(v2*255/100);b=(uint32_t)(v3*255/100);}if(reg<1024){colors[reg]=((r&0xFF)<<16)|((g&0xFF)<<8)|(b&0xFF);}currentColor=reg;}else{if(reg<1024){currentColor=reg;}}i--;continue;}
        if(ch=='"'){i++;while(i<data.length&&[data characterAtIndex:i]!='$'&&[data characterAtIndex:i]!='-'&&[data characterAtIndex:i]>=32)i++;i--;continue;}
        if(ch=='$'){x=0;continue;}
        if(ch=='-'){x=0;band++;continue;}
        if(ch>=0x3f&&ch<=0x7e){int bits=ch-0x3f;for(int b=0;b<6;b++){if(bits&(1<<b)){NSUInteger px=x,py=band*6+b;if(px<maxWidth&&py<maxHeight){uint8_t *p=pixels+(py*maxWidth+px)*4;p[0]=(colors[currentColor]>>16)&0xFF;p[1]=(colors[currentColor]>>8)&0xFF;p[2]=colors[currentColor]&0xFF;p[3]=0xFF;}}}x++;if(x>sixelWidth)sixelWidth=x;if(band*6+6>sixelHeight)sixelHeight=band*6+6;continue;}
    }
    if(sixelWidth&&sixelHeight){NSUInteger imgW=MIN(sixelWidth,maxWidth),imgH=MIN(sixelHeight,maxHeight);CGColorSpaceRef cs=CGColorSpaceCreateDeviceRGB();CGContextRef ctx=CGBitmapContextCreate(pixels,maxWidth,maxHeight,8,maxWidth*4,cs,(CGBitmapInfo)kCGImageAlphaPremultipliedLast);CGImageRef image=ctx?CGBitmapContextCreateImage(ctx):NULL;if(ctx)CGContextRelease(ctx);if(cs)CGColorSpaceRelease(cs);if(image){CGImageRef subImage=CGImageCreateWithImageInRect(image,CGRectMake(0,0,imgW,imgH));if(subImage){CGImageRelease(image);image=subImage;}[self renderImage:image atRow:cursorRow col:cursorCol width:0 height:0 scale:YES];CGImageRelease(image);}_cursorY=MIN(_rows-1,cursorRow+(imgH+_cellHeight-1)/_cellHeight);_cursorX=0;}
    free(pixels);
}
- (void)consumeKittyGraphicBytes:(const uint8_t *)bytes length:(NSUInteger)length {
    if(length<2)return;
    if(!_imageQueue)_imageQueue=dispatch_queue_create("com.termatica.image",dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,QOS_CLASS_UTILITY,0));if(!_inlineImages)_inlineImages=[NSMutableDictionary dictionary];if(!_kittyImageIDs)_kittyImageIDs=[NSMutableDictionary dictionary];if(!_kittyStoredImages)_kittyStoredImages=[NSMutableDictionary dictionary];if(!_kittyPendingImages)_kittyPendingImages=[NSMutableDictionary dictionary];if(!_kittyEncodedGraphic)_kittyEncodedGraphic=[NSMutableData data];if(!_animatedImages)_animatedImages=[NSMutableDictionary dictionary];
    NSUInteger separator=NSNotFound;
    for(NSUInteger i=1;i<length;i++)if(bytes[i]==';'||bytes[i]==':'){separator=i;break;}
    if(separator==NSNotFound)return;
    const uint8_t *rawValue=NULL;NSUInteger rawLength=0;uint8_t action='t';BOOL more=NO;
    TKittyByteControls(bytes,separator,&action,&more);
    if(action=='q'||action=='d'){
        NSString *imageID=nil;if(TKittyByteParameter(bytes,separator,'i',&rawValue,&rawLength)&&rawLength)imageID=[[NSString alloc]initWithBytes:rawValue length:rawLength encoding:NSASCIIStringEncoding];
        if(action=='q'){[self queryImageWithID:imageID];return;}
        [self deleteImageWithID:imageID];[self markAllDamage];[self refreshTextView];return;
    }
    if(!_kittyGraphicHeader.length){
        _kittyGraphicHeader=[[NSString alloc]initWithBytes:bytes+1 length:separator-1 encoding:NSASCIIStringEncoding]?:@"";
        NSUInteger format=TKittyByteInteger(bytes,separator,'f');
        _kittyEncodedAllZero=!format||format==32;
        _kittyEncodedZeroPrefixLength=0;
    }
    NSUInteger payloadStart=separator+1;
    if(payloadStart<length){
        NSUInteger size=length-payloadStart,total=_kittyEncodedGraphic.length+_kittyEncodedZeroPrefixLength;
        if(size>100663296-total){
            _kittyEncodedGraphic=[NSMutableData data];_kittyGraphicHeader=nil;
            _kittyEncodedAllZero=NO;_kittyEncodedZeroPrefixLength=0;return;
        }
        const uint8_t *payload=bytes+payloadStart;
        // Defer allocation until nonzero pixels arrive. Only final padding can be elided.
        if(_kittyEncodedAllZero&&(!more||payload[size-1]!='=')&&TKittyBase64IsZero(payload,size)){
            _kittyEncodedZeroPrefixLength+=size;
        }else{
            _kittyEncodedAllZero=NO;
            if(_kittyEncodedZeroPrefixLength){
                [_kittyEncodedGraphic setLength:_kittyEncodedZeroPrefixLength];
                memset(_kittyEncodedGraphic.mutableBytes,'A',_kittyEncodedZeroPrefixLength);
                _kittyEncodedZeroPrefixLength=0;
            }
            [_kittyEncodedGraphic appendBytes:payload length:size];
        }
    }
    if(more)return;
    NSData *encoded=_kittyEncodedGraphic;_kittyEncodedGraphic=[NSMutableData data];NSString *firstHeader=_kittyGraphicHeader?:@"";_kittyGraphicHeader=nil;BOOL allZero=_kittyEncodedAllZero&&_kittyEncodedZeroPrefixLength>0;_kittyEncodedAllZero=NO;_kittyEncodedZeroPrefixLength=0;
    NSMutableDictionary *firstParams=[NSMutableDictionary dictionary];
    for(NSString *pair in [firstHeader componentsSeparatedByString:@","]){NSRange eq=[pair rangeOfString:@"="];if(eq.location!=NSNotFound)firstParams[[pair substringToIndex:eq.location]]=[pair substringFromIndex:eq.location+1];}
    NSString *requestedAction=firstParams[@"a"]?:@"t",*requestedID=firstParams[@"i"];
    if([requestedAction isEqual:@"p"]&&!encoded.length&&requestedID.length){NSDictionary *pending=_kittyPendingImages[requestedID];NSData *pendingData=pending[@"encoded"];NSDictionary *pendingParams=pending[@"params"];if(pendingData.length||[pending[@"transparent"] boolValue]){encoded=pendingData?:NSData.data;allZero=[pending[@"transparent"] boolValue];NSMutableDictionary *merged=[pendingParams mutableCopy]?:[NSMutableDictionary dictionary];[merged addEntriesFromDictionary:firstParams];firstParams=merged;}}
    if([requestedAction isEqual:@"t"]){if(requestedID.length)_kittyPendingImages[requestedID]=@{@"encoded":encoded?:NSData.data,@"params":[firstParams copy],@"transparent":@(allZero)};return;}
    __weak typeof(self) weakSelf=self;dispatch_queue_t parseQueue=_parseQueue;NSUInteger maximumWidth=_cols*_cellWidth,maximumHeight=_rows*_cellHeight;
    if(allZero){
        NSString *finalAction=firstParams[@"a"]?:@"t",*finalID=firstParams[@"i"];NSUInteger row=(NSUInteger)[firstParams[@"r"] integerValue],col=(NSUInteger)[firstParams[@"c"] integerValue],width=(NSUInteger)[firstParams[@"s"] integerValue],height=(NSUInteger)[firstParams[@"v"] integerValue];if(!width||!height||width>8192||height>8192)return;
        if(maximumWidth&&maximumHeight&&(width>maximumWidth||height>maximumHeight)){CGFloat scale=MIN((CGFloat)maximumWidth/width,(CGFloat)maximumHeight/height);width=MAX(1,(NSUInteger)(width*scale));height=MAX(1,(NSUInteger)(height*scale));}
        dispatch_async(_imageQueue,^{__strong typeof(weakSelf) imageSelf=weakSelf;if(!imageSelf)return;NSString *sizeKey=[NSString stringWithFormat:@"%lux%lu",(unsigned long)width,(unsigned long)height];id retainedImage=imageSelf->_transparentKittyImages[sizeKey];if(!retainedImage){CGColorSpaceRef space=CGColorSpaceCreateDeviceRGB();CGContextRef context=space?CGBitmapContextCreate(NULL,width,height,8,width*4,space,(CGBitmapInfo)kCGImageAlphaPremultipliedLast):NULL;if(space)CGColorSpaceRelease(space);if(!context)return;CGContextClearRect(context,CGRectMake(0,0,width,height));CGImageRef image=CGBitmapContextCreateImage(context);CGContextRelease(context);if(!image)return;retainedImage=CFBridgingRelease(image);if(imageSelf->_transparentKittyImages.count>=16)[imageSelf->_transparentKittyImages removeAllObjects];imageSelf->_transparentKittyImages[sizeKey]=retainedImage;}dispatch_async(parseQueue,^{__strong typeof(weakSelf) self=weakSelf;if(!self)return;CGImageRef decoded=(__bridge CGImageRef)retainedImage;if(finalID.length)self->_kittyStoredImages[finalID]=retainedImage;if([finalAction isEqual:@"T"]||[finalAction isEqual:@"p"]){NSUInteger targetRow=row?:self->_cursorY,targetCol=col?:self->_cursorX;[self renderImage:decoded atRow:targetRow col:targetCol width:0 height:0 scale:NO];if(finalID.length)self->_kittyImageIDs[finalID]=@((targetRow<<16)|targetCol);}});});return;
    }
    dispatch_async(_imageQueue,^{
        __strong typeof(weakSelf) imageSelf=weakSelf;if(!imageSelf)return;
        NSUInteger format=(NSUInteger)[firstParams[@"f"] integerValue],width=(NSUInteger)[firstParams[@"s"] integerValue],height=(NSUInteger)[firstParams[@"v"] integerValue];if(!format)format=32;
        CGImageRef image=NULL;
        BOOL transparent=encoded.length&&format==32&&width&&height&&width<=8192&&height<=8192&&TKittyBase64IsZero(encoded.bytes,encoded.length);
        if(transparent){
            if(maximumWidth&&maximumHeight&&(width>maximumWidth||height>maximumHeight)){CGFloat scale=MIN((CGFloat)maximumWidth/width,(CGFloat)maximumHeight/height);width=MAX(1,(NSUInteger)(width*scale));height=MAX(1,(NSUInteger)(height*scale));}
            NSString *sizeKey=[NSString stringWithFormat:@"%lux%lu",(unsigned long)width,(unsigned long)height];id cached=imageSelf->_transparentKittyImages[sizeKey];if(cached)image=CGImageRetain((__bridge CGImageRef)cached);else{CGColorSpaceRef space=CGColorSpaceCreateDeviceRGB();CGContextRef context=space?CGBitmapContextCreate(NULL,width,height,8,width*4,space,(CGBitmapInfo)kCGImageAlphaPremultipliedLast):NULL;if(space)CGColorSpaceRelease(space);if(context){CGContextClearRect(context,CGRectMake(0,0,width,height));image=CGBitmapContextCreateImage(context);CGContextRelease(context);if(image){if(imageSelf->_transparentKittyImages.count>=16)[imageSelf->_transparentKittyImages removeAllObjects];imageSelf->_transparentKittyImages[sizeKey]=CFBridgingRelease(CGImageRetain(image));}}}
        }else{
            NSData *raw=[[NSData alloc]initWithBase64EncodedData:encoded options:0];if(!raw.length)return;
            if(format==32&&width&&height&&width<=8192&&height<=8192&&raw.length/4>=width*height){CGDataProviderRef provider=CGDataProviderCreateWithCFData((__bridge CFDataRef)raw);CGColorSpaceRef space=CGColorSpaceCreateDeviceRGB();if(provider&&space)image=CGImageCreate(width,height,8,32,width*4,space,(CGBitmapInfo)(kCGBitmapByteOrderDefault|kCGImageAlphaPremultipliedLast),provider,NULL,false,kCGRenderingIntentDefault);if(space)CGColorSpaceRelease(space);if(provider)CGDataProviderRelease(provider);}else{CGImageSourceRef source=CGImageSourceCreateWithData((__bridge CFDataRef)raw,NULL);if(source){image=CGImageSourceCreateImageAtIndex(source,0,NULL);CFRelease(source);}}
        }
        if(!image)return;
        NSUInteger imageWidth=CGImageGetWidth(image),imageHeight=CGImageGetHeight(image);if(!transparent&&maximumWidth&&maximumHeight&&(imageWidth>maximumWidth||imageHeight>maximumHeight)){CGFloat scale=MIN((CGFloat)maximumWidth/imageWidth,(CGFloat)maximumHeight/imageHeight);NSUInteger scaledWidth=MAX(1,(NSUInteger)(imageWidth*scale)),scaledHeight=MAX(1,(NSUInteger)(imageHeight*scale));CGColorSpaceRef colorSpace=CGColorSpaceCreateDeviceRGB();CGContextRef context=colorSpace?CGBitmapContextCreate(NULL,scaledWidth,scaledHeight,8,scaledWidth*4,colorSpace,(CGBitmapInfo)kCGImageAlphaPremultipliedLast):NULL;if(context){CGContextDrawImage(context,CGRectMake(0,0,scaledWidth,scaledHeight),image);CGImageRef scaled=CGBitmapContextCreateImage(context);if(scaled){CGImageRelease(image);image=scaled;}CGContextRelease(context);}if(colorSpace)CGColorSpaceRelease(colorSpace);}
        id retainedImage=CFBridgingRelease(image);NSString *finalAction=firstParams[@"a"]?:@"t",*finalID=firstParams[@"i"];NSUInteger row=(NSUInteger)[firstParams[@"r"] integerValue],col=(NSUInteger)[firstParams[@"c"] integerValue];
        dispatch_async(parseQueue,^{__strong typeof(weakSelf) self=weakSelf;if(!self)return;CGImageRef decoded=(__bridge CGImageRef)retainedImage;if(finalID.length)self->_kittyStoredImages[finalID]=retainedImage;if([finalAction isEqual:@"T"]||[finalAction isEqual:@"p"]){NSUInteger targetRow=row?:self->_cursorY,targetCol=col?:self->_cursorX;[self renderImage:decoded atRow:targetRow col:targetCol width:0 height:0 scale:NO];if(finalID.length)self->_kittyImageIDs[finalID]=@((targetRow<<16)|targetCol);}});
    });
}
- (void)startAnimationTimer {if(_animationTimer)return;uint64_t delay=100;for(NSString *imageID in _animatedImages){NSDictionary *anim=_animatedImages[imageID];NSArray *delays=anim[@"delays"];if(delays.count){NSUInteger cur=[anim[@"current"] unsignedIntegerValue];if(cur<delays.count){uint64_t d=[delays[cur] unsignedIntegerValue];delay=MIN(delay,d);}}}delay=MAX(UINT64_C(1),delay);dispatch_source_t timer=dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,dispatch_get_main_queue());if(!timer)return;dispatch_source_set_timer(timer,dispatch_time(DISPATCH_TIME_NOW,delay*NSEC_PER_MSEC),delay*NSEC_PER_MSEC,10*NSEC_PER_MSEC);__weak typeof(self) weakSelf=self;dispatch_source_set_event_handler(timer,^{__strong typeof(weakSelf) self=weakSelf;if(!self)return;[self advanceAnimation];dispatch_source_t active=self->_animationTimer;if(active&&active==timer){dispatch_source_cancel(active);self->_animationTimer=nil;[self startAnimationTimer];}});dispatch_resume(timer);_animationTimer=timer;}
- (void)advanceAnimation {if(!_animatedImages.count){if(_animationTimer){dispatch_source_cancel(_animationTimer);_animationTimer=nil;}return;}for(NSString *imageID in _animatedImages.allKeys){NSMutableDictionary *anim=[_animatedImages[imageID] mutableCopy];NSUInteger count=[anim[@"count"] unsignedIntegerValue],current=[anim[@"current"] unsignedIntegerValue];current=(current+1)%count;anim[@"current"]=@(current);_animatedImages[imageID]=anim;NSNumber *posKey=_kittyImageIDs[imageID];if(!posKey)continue;NSDictionary *frames=anim[@"frames"];id frameObject=frames[@(current)];CGImageRef frame=(__bridge CGImageRef)frameObject;if(!frame)continue;_inlineImages[posKey]=frameObject;NSUInteger v=posKey.unsignedIntegerValue,row=v>>16,col=v&0xFFFF;NSUInteger cellsW=MAX(1,(CGImageGetWidth(frame)+_cellWidth-1)/_cellWidth),cellsH=MAX(1,(CGImageGetHeight(frame)+_cellHeight-1)/_cellHeight);[self markDamageX:col y:row width:cellsW height:cellsH];}[self refreshTextView];}
- (void)parseIterm2Image:(NSString *)osc {
    NSUInteger cursorRow=_cursorY,cursorCol=_cursorX;NSString *body=[osc substringFromIndex:@"1337;File=".length];NSUInteger colonLoc=[body rangeOfString:@":"].location;
    NSString *params=colonLoc==NSNotFound?body:[body substringToIndex:colonLoc];NSString *base64=colonLoc==NSNotFound?@"":[body substringFromIndex:colonLoc+1];
    NSUInteger destWidth=0,destHeight=0;BOOL preserveAspect=YES,inlineMode=YES;
    for(NSString *pair in [params componentsSeparatedByString:@";"]){NSRange eq=[pair rangeOfString:@"="];if(eq.location==NSNotFound)continue;NSString *key=[pair substringToIndex:eq.location],*value=[pair substringFromIndex:eq.location+1];if([key isEqual:@"width"])destWidth=[value integerValue];else if([key isEqual:@"height"])destHeight=[value integerValue];else if([key isEqual:@"preserveAspectRatio"])preserveAspect=[value boolValue];else if([key isEqual:@"inline"])inlineMode=[value boolValue];}
    if(!base64.length)return;NSData *rawData=[[NSData alloc]initWithBase64EncodedString:base64 options:NSDataBase64DecodingIgnoreUnknownCharacters];if(!rawData.length)return;
    CGImageSourceRef src=CGImageSourceCreateWithData((__bridge CFDataRef)rawData,NULL);if(!src)return;CGImageRef image=CGImageSourceCreateImageAtIndex(src,0,NULL);CFRelease(src);if(!image)return;
    NSUInteger imgW=CGImageGetWidth(image),imgH=CGImageGetHeight(image);
    if(destWidth>0||destHeight>0){if(destWidth==0)destWidth=imgW;if(destHeight==0)destHeight=imgH;if(preserveAspect){CGFloat sc=MIN((CGFloat)destWidth/imgW,(CGFloat)destHeight/imgH);destWidth=MAX(1,(NSUInteger)(imgW*sc));destHeight=MAX(1,(NSUInteger)(imgH*sc));}CGColorSpaceRef cs=CGColorSpaceCreateDeviceRGB();CGContextRef ctx=cs?CGBitmapContextCreate(NULL,destWidth,destHeight,8,destWidth*4,cs,(CGBitmapInfo)kCGImageAlphaPremultipliedLast):NULL;if(ctx){CGContextSetRGBFillColor(ctx,0,0,0,0);CGContextFillRect(ctx,CGRectMake(0,0,destWidth,destHeight));CGContextDrawImage(ctx,CGRectMake(0,0,destWidth,destHeight),image);CGImageRef scaled=CGBitmapContextCreateImage(ctx);if(scaled){CGImageRelease(image);image=scaled;}CGContextRelease(ctx);}if(cs)CGColorSpaceRelease(cs);}
    NSUInteger renderedHeight=CGImageGetHeight(image);[self renderImage:image atRow:cursorRow col:cursorCol width:0 height:0 scale:YES];CGImageRelease(image);
    if(inlineMode){NSUInteger cellsH=(renderedHeight+_cellHeight-1)/_cellHeight;_cursorY=MIN(_rows-1,cursorRow+cellsH);_cursorX=0;}
}
- (void)searchScrollback {
    dispatch_async(dispatch_get_main_queue(),^{
        if(self->_searchActive){[self closeSearch];return;}
        self->_searchActive=YES;
        CGFloat w=self.bounds.size.width,h=self.bounds.size.height;
        CGFloat barH=self.config->searchOverlayHeight,barW=MIN(self.config->searchOverlayWidth,MAX(180,w-self.config.padding*2));
        CGFloat barX=w-barW-self.config.padding-self.leadingOverlayInset-4;
        CGFloat barY=h-barH-self.config.padding-self.safeAreaInsets.bottom-4;
        NSView *overlay=[[NSView alloc]initWithFrame:NSMakeRect(barX,barY,barW,barH)];
        overlay.wantsLayer=YES;overlay.layer.cornerRadius=self.config->searchOverlayCornerRadius;overlay.layer.masksToBounds=YES;
        overlay.layer.backgroundColor=[self.config.panel colorWithAlphaComponent:0.96].CGColor;
        overlay.layer.borderColor=[self.config.accent colorWithAlphaComponent:0.5].CGColor;
        overlay.layer.borderWidth=1;
        CGFloat controlHeight=MIN(22,barH-8),counterWidth=MIN(100,barW*0.28),caseWidth=30,fieldWidth=MAX(70,barW-8-4-caseWidth-counterWidth-8);
        self->_searchField=[[NSTextField alloc]initWithFrame:NSMakeRect(8,(barH-controlHeight)/2,fieldWidth,controlHeight)];
        self->_searchField.placeholderString=@"Search scrollback";
        self->_searchField.target=self;self->_searchField.action=@selector(executeSearch:);
        self->_searchField.bezelStyle=NSTextFieldRoundedBezel;
        self->_searchField.textColor=self.config.foreground;
        self->_searchField.font=[NSFont fontWithName:self.config.fontName size:self.config.fontSize]?:[NSFont monospacedSystemFontOfSize:self.config.fontSize weight:NSFontWeightRegular];
        self->_searchField.backgroundColor=self.config.panel;
        NSButton *caseBtn=[NSButton checkboxWithTitle:@"Aa" target:self action:@selector(toggleSearchCase:)];
        caseBtn.frame=NSMakeRect(8+fieldWidth+4,(barH-controlHeight)/2,caseWidth,controlHeight);caseBtn.contentTintColor=self.config.accent;
        self->_searchCounter=[[NSTextField alloc]initWithFrame:NSMakeRect(barW-counterWidth-8,(barH-controlHeight)/2,counterWidth,controlHeight)];
        self->_searchCounter.editable=NO;self->_searchCounter.bezeled=NO;self->_searchCounter.stringValue=@"";
        self->_searchCounter.alignment=NSTextAlignmentRight;
        self->_searchCounter.textColor=self.config.muted?:self.config.foreground;
        self->_searchCounter.font=[NSFont fontWithName:self.config.fontName size:11]?:[NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
        [overlay addSubview:self->_searchField];[overlay addSubview:caseBtn];[overlay addSubview:self->_searchCounter];
        [overlay setValue:@(0x5345) forKey:@"tag"];
        [self addSubview:overlay];
        CABasicAnimation *slide=[CABasicAnimation animationWithKeyPath:@"opacity"];slide.fromValue=@0;slide.toValue=@1;slide.duration=self.config->layoutAnimationDuration/MAX(0.25,self.config.animationSpeed);[overlay.layer addAnimation:slide forKey:@"fade"];
        [self.window makeFirstResponder:self->_searchField];
    });
}
- (void)closeSearch {
    _searchActive=NO;_searchString=nil;_searchCaseSensitive=NO;[_searchResults removeAllObjects];
    [_searchField removeFromSuperview];_searchField=nil;
    [_searchCounter removeFromSuperview];_searchCounter=nil;
    for(NSView *v in self.subviews)if([v respondsToSelector:@selector(valueForKey:)]&&[[v valueForKey:@"tag"] unsignedIntegerValue]==0x5345){[v removeFromSuperview];break;}
    _historyOffset=0;[self setNeedsDisplay:YES];
}
- (void)executeSearch:(id)sender {
    NSString *query=_searchField.stringValue;
    if(!query.length){[self closeSearch];return;}
    _searchString=query;[_searchResults removeAllObjects];_searchIndex=0;
    NSUInteger regexOpts=_searchCaseSensitive?0:NSRegularExpressionCaseInsensitive;
    NSRegularExpression *regex=[NSRegularExpression regularExpressionWithPattern:query options:regexOpts error:nil]?:[NSRegularExpression regularExpressionWithPattern:[NSRegularExpression escapedPatternForString:query] options:regexOpts error:nil];
    if(!regex)return;
    @synchronized(self){
    for(NSInteger y=0;y<(NSInteger)(_historyCount+_rows);y++){
        NSData *hold=nil;const TCell *line=[self lineAtDocumentIndex:y temporary:&hold];
        if(!line)continue;
        NSMutableString *rowText=[NSMutableString stringWithCapacity:_cols];
        NSUInteger limit=_cols;
        while(limit&&(!line[limit-1].ch||line[limit-1].ch==' ')&&!(line[limit-1].flags&TContinuation))limit--;
        unichar run[256];NSUInteger used=0;
        for(NSUInteger x=0;x<limit;x++){
            if(line[x].flags&TContinuation)continue;
            uint32_t ch=line[x].ch?:' ';
            if(ch<=0xffff){run[used++]=ch;if(used<256)continue;}
            if(used){[rowText appendString:[NSString stringWithCharacters:run length:used]];used=0;}
            if(ch>0xffff)[rowText appendString:[self stringForCodepoint:ch]];
        }
        if(used)[rowText appendString:[NSString stringWithCharacters:run length:used]];
        NSString *trimmed=rowText;
        NSArray *matches=[regex matchesInString:trimmed options:0 range:NSMakeRange(0,trimmed.length)];
        for(NSTextCheckingResult *m in matches)[_searchResults addObject:@{@"row":@(y),@"range":NSStringFromRange(m.range)}];
    }
    }
    if(_searchCounter)_searchCounter.stringValue=[NSString stringWithFormat:@"%lu/%lu",(unsigned long)(_searchResults.count?_searchIndex+1:0),(unsigned long)_searchResults.count];
    if(_searchResults.count)[self navigateSearch:0];else NSBeep();
}
- (void)navigateSearch:(NSInteger)direction {
    if(!_searchResults.count)return;
    _searchIndex=(_searchIndex+direction+_searchResults.count)%_searchResults.count;
    if(_searchCounter)_searchCounter.stringValue=[NSString stringWithFormat:@"%lu/%lu",(unsigned long)(_searchIndex+1),(unsigned long)_searchResults.count];
    NSDictionary *result=_searchResults[_searchIndex];
    NSInteger row=[result[@"row"] integerValue];
    NSInteger histRow=row-(NSInteger)_historyCount;
    if(histRow<0){_historyOffset=MIN((NSInteger)_historyCount,-histRow);[self setNeedsDisplay:YES];}else{_historyOffset=0;[self setNeedsDisplay:YES];}
}
- (void)toggleSearchCase:(id)sender{_searchCaseSensitive=[(NSButton *)sender state]==NSControlStateValueOn;[self executeSearch:nil];}
- (BOOL)cellInSearchResult:(NSUInteger)x y:(NSUInteger)y {
    if(!_searchActive||!_searchResults.count)return NO;
    NSDictionary *result=_searchResults[_searchIndex];
    NSInteger resultRow=[result[@"row"] integerValue];
    if((NSInteger)y-_historyOffset!=resultRow-(NSInteger)_historyCount)return NO;
    NSRange r=NSRangeFromString(result[@"range"]);
    return x>=r.location&&x<NSMaxRange(r);
}
@end

@class TWindowController;

@interface TExtensionHost : NSObject
@property NSMutableArray<NSDictionary *> *commands;
@property TConfig *config;
@property (copy) void (^commandsChanged)(void);
@property(weak) TTerminalView *activeTerminal;
- (void)loadExtensions;
- (void)unloadExtensions;
- (void)executeCommand:(NSDictionary *)command context:(NSDictionary *)context terminal:(TTerminalView *)terminal;
@end

@implementation TExtensionHost { NSMutableDictionary<NSString *,NSPipe *> *_inputs; NSMutableDictionary<NSString *,NSTask *> *_tasks; }
- (instancetype)init { if((self=[super init])){_commands=[NSMutableArray array];_inputs=[NSMutableDictionary dictionary];_tasks=[NSMutableDictionary dictionary];}return self; }
- (NSString *)directory { return [TConfigDirectoryPath() stringByAppendingPathComponent:@"extensions"]; }
- (void)unloadExtensions {for(NSTask *task in _tasks.allValues){[(NSPipe *)task.standardOutput fileHandleForReading].readabilityHandler=nil;if(task.isRunning)[task terminate];}[_tasks removeAllObjects];[_inputs removeAllObjects];[_commands removeAllObjects];self.activeTerminal=nil;if(self.commandsChanged)self.commandsChanged();}
- (void)loadExtensions {
    [self unloadExtensions];
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:self.directory withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *name in [fm contentsOfDirectoryAtPath:self.directory error:nil] ?: @[]) {
        if(!TSafeIdentifier(name)){TLog(@"ignored extension with unsafe directory name: %@",name);continue;}
        if(![self.config isPluginEnabled:name]){TLog(@"plugin %@ disabled",name);continue;}
        NSString *root = [self.directory stringByAppendingPathComponent:name];
        NSData *data = [NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"extension.json"]];
        if (!data) continue;
        NSDictionary *manifest = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSString *entry = manifest[@"entry"];
        NSString *identifier = manifest[@"id"] ?: name;
        if (!TSafeIdentifier(identifier)||!entry.length){TLog(@"ignored extension %@ with invalid manifest",name);continue;}
        NSArray *builtIn=TBuiltInCommands(name);if(builtIn.count||[@[@"hyprland-layout",@"hidden-path",@"unicode-rendering",@"osc-integration",@"borderless-window"] containsObject:name]){for(NSDictionary *definition in builtIn){NSMutableDictionary *command=[definition mutableCopy];command[@"extension"]=identifier;[_commands addObject:command];}TLog(@"plugin %@ loaded declaratively without a helper process",name);continue;}
        NSString *path = [root stringByAppendingPathComponent:entry];
        if(!TSafeExtensionExecutable(root,entry)){TLog(@"ignored extension %@ because its entry is unsafe, not user-owned, or writable by other users",name);continue;}

        NSTask *task = [NSTask new];
        task.executableURL = [NSURL fileURLWithPath:path];
        task.currentDirectoryURL = [NSURL fileURLWithPath:root];
        NSPipe *input = [NSPipe pipe], *output = [NSPipe pipe];
        task.standardInput = input; task.standardOutput = output; task.standardError = NSFileHandle.fileHandleWithNullDevice;
        NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
        env[@"TERMATICA_EXTENSION_ID"] = identifier;
        env[@"TERMATICA_PROTOCOL_VERSION"] = @"1";
        task.environment = env;

        __weak typeof(self) weakSelf = self;
        __block NSMutableData *pending = [NSMutableData data];
        output.fileHandleForReading.readabilityHandler = ^(NSFileHandle *handle) {
            NSData *chunk = handle.availableData;
            if (!chunk.length) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                [pending appendData:chunk];
                if(pending.length>1048576){TLog(@"extension %@ exceeded its output buffer limit",identifier);[pending setLength:0];if(task.isRunning)[task terminate];return;}
                while (YES) {
                    const uint8_t *bytes = pending.bytes;
                    NSUInteger newline = NSNotFound;
                    for (NSUInteger i = 0; i < pending.length; i++) if (bytes[i] == '\n') { newline = i; break; }
                    if (newline == NSNotFound){if(pending.length>65536){TLog(@"extension %@ emitted an oversized message",identifier);[pending setLength:0];if(task.isRunning)[task terminate];}break;}
                    NSData *line = [pending subdataWithRange:NSMakeRange(0, newline)];
                    [pending replaceBytesInRange:NSMakeRange(0, newline + 1) withBytes:NULL length:0];
                    NSDictionary *message = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
                    NSString *method = message[@"method"];
                    if ([method isEqual:@"command.register"]) {
                        NSMutableDictionary *command = [message[@"params"] mutableCopy];
                        if (command[@"id"] && command[@"title"]) {
                            command[@"extension"] = identifier;
                            [weakSelf.commands addObject:command];
                            if (weakSelf.commandsChanged) weakSelf.commandsChanged();
                        }
                    } else if ([method isEqual:@"terminal.sendText"]) {
                        NSString *text = message[@"params"][@"text"];
                        if (text.length) [weakSelf.activeTerminal sendString:text];
                    } else if ([method isEqual:@"ui.notify"]) {
                        NSString *text = message[@"params"][@"message"];
                        if (text.length) TLog(@"extension %@: %@", identifier, text);
                    }
                }
            });
        };
        NSError *error = nil;
        if ([task launchAndReturnError:&error]) {
            _tasks[identifier] = task; _inputs[identifier] = input;
            [self send:@{@"jsonrpc":@"2.0", @"method":@"initialize",
                         @"params":@{@"protocolVersion":@1, @"appVersion":TCurrentVersion()}} to:identifier];
        } else TLog(@"extension %@ failed to launch: %@", identifier, error.localizedDescription);
    }
    if (self.commandsChanged) self.commandsChanged();
}
- (void)send:(NSDictionary *)message to:(NSString *)identifier {NSPipe *pipe=_inputs[identifier];if(!pipe)return;NSData *json=[NSJSONSerialization dataWithJSONObject:message options:0 error:nil];NSMutableData *line=[json mutableCopy];[line appendBytes:"\n" length:1];@try{[pipe.fileHandleForWriting writeData:line];}@catch(NSException *e){} }
- (void)executeCommand:(NSDictionary *)command context:(NSDictionary *)context terminal:(TTerminalView *)terminal {NSString *nativeCommand=command[@"terminalCommand"];if(nativeCommand.length){NSString *query=context[@"query"]?:@"";NSString *text=[NSString stringWithFormat:@"%@%@\r",nativeCommand,query.length?[NSString stringWithFormat:@" %@",TShellQuote(query)]:@""];[terminal sendString:text];return;}NSString *ext=command[@"extension"];if(!ext)return;self.activeTerminal=terminal;NSMutableDictionary *params=[context mutableCopy];params[@"id"]=command[@"id"]?:@"";[self send:@{@"jsonrpc":@"2.0",@"method":@"command.execute",@"params":params} to:ext];}
@end

@interface TTabButton : NSButton
@property TConfig *config;
@property BOOL selectedTab;
@property BOOL hovered;
@property NSTrackingArea *hoverTrackingArea;
- (void)applyStyleAnimated:(BOOL)animated;
@end

@implementation TTabButton
- (instancetype)initWithFrame:(NSRect)frameRect {if((self=[super initWithFrame:frameRect])){self.bordered=NO;self.wantsLayer=YES;self.layer.masksToBounds=YES;self.alignment=NSTextAlignmentCenter;self.focusRingType=NSFocusRingTypeNone;}return self;}
- (void)updateTrackingAreas {[super updateTrackingAreas];if(self.hoverTrackingArea)[self removeTrackingArea:self.hoverTrackingArea];self.hoverTrackingArea=[[NSTrackingArea alloc]initWithRect:self.bounds options:NSTrackingMouseEnteredAndExited|NSTrackingActiveInKeyWindow|NSTrackingInVisibleRect owner:self userInfo:nil];[self addTrackingArea:self.hoverTrackingArea];}
- (void)mouseEntered:(NSEvent *)event {self.hovered=YES;[self applyStyleAnimated:YES];}
- (void)mouseExited:(NSEvent *)event {self.hovered=NO;[self applyStyleAnimated:YES];}
- (void)applyStyleAnimated:(BOOL)animated {self.layer.cornerRadius=self.config->tabButtonCornerRadius;self.font=[NSFont fontWithName:self.config.fontName size:self.config->tabButtonFontSize]?:[NSFont monospacedDigitSystemFontOfSize:self.config->tabButtonFontSize weight:NSFontWeightMedium];NSColor *fill=self.selectedTab?[self.config.accent colorWithAlphaComponent:self.config->tabSelectedOpacity]:(self.hovered?[self.config.selection colorWithAlphaComponent:self.config->tabHoverOpacity]:NSColor.clearColor);self.layer.backgroundColor=fill.CGColor;self.contentTintColor=(self.selectedTab||self.hovered)?self.config.foreground:self.config.muted;CGFloat opacity=self.selectedTab?1:(self.hovered?0.94:0.72);if(!animated){self.alphaValue=opacity;return;}[NSAnimationContext runAnimationGroup:^(NSAnimationContext *context){context.duration=self.config->layoutAnimationDuration/MAX(0.25,self.config.animationSpeed);context.timingFunction=[CAMediaTimingFunction functionWithControlPoints:0.11f :1.0f :0.2f :1.0f];self.animator.alphaValue=opacity;} completionHandler:nil];}
@end

@interface TTabRailView : NSView
@property TConfig *config;
@property NSUInteger tabCount;
@property (copy) void (^scrollTabs)(NSInteger direction);
@end

@implementation TTabRailView
- (BOOL)isFlipped{return YES;}
- (BOOL)isOpaque{return NO;}
- (void)scrollWheel:(NSEvent *)event {CGFloat delta=fabs(event.scrollingDeltaY)>=fabs(event.scrollingDeltaX)?event.scrollingDeltaY:event.scrollingDeltaX;if(fabs(delta)<0.01)return;void(^handler)(NSInteger)=self.scrollTabs;if(handler)handler(delta>0?-1:1);}
- (void)drawRect:(NSRect)dirtyRect {NSRect box=NSInsetRect(self.bounds,0.5,0.5);NSBezierPath *shape=[NSBezierPath bezierPathWithRoundedRect:box xRadius:self.config->tabRailCornerRadius yRadius:self.config->tabRailCornerRadius];CGFloat fillAlpha=self.config.blur?self.config->tabRailBlurOpacity:self.config->tabRailOpacity;[[self.config.panel colorWithAlphaComponent:fillAlpha]setFill];[shape fill];if(self.config.hyprlandLayout)return;if(!self.config.blur){[[self.config.muted colorWithAlphaComponent:MIN(1,self.config->tabHoverOpacity*0.47)]setStroke];shape.lineWidth=1;[shape stroke];}if(self.tabCount>1){CGFloat inset=self.config->tabButtonInset,item=(self.bounds.size.height-inset*2)/self.tabCount;[[self.config.muted colorWithAlphaComponent:self.config.blur?self.config->tabRailBlurOpacity*0.38:self.config->tabSelectedOpacity*0.77]setStroke];for(NSUInteger i=1;i<self.tabCount;i++){NSBezierPath *line=[NSBezierPath bezierPath];[line moveToPoint:NSMakePoint(inset+self.config->tabRailMargin/2,inset+i*item)];[line lineToPoint:NSMakePoint(self.bounds.size.width-inset-self.config->tabRailMargin/2,inset+i*item)];line.lineWidth=1;[line stroke];}}}
@end

@interface TTabEdgeView : NSView
@property TConfig *config;
@end

@implementation TTabEdgeView
- (BOOL)isOpaque{return NO;}
- (void)drawRect:(NSRect)dirtyRect {NSBezierPath *arrow=[NSBezierPath bezierPath];CGFloat mid=NSMidY(self.bounds),half=MIN(4,NSHeight(self.bounds)*0.3),left=MAX(1,self.config->tabCollapsedPeek*0.35),right=MIN(NSWidth(self.bounds)-1,left+4);[arrow moveToPoint:NSMakePoint(left,mid-half)];[arrow lineToPoint:NSMakePoint(right,mid)];[arrow lineToPoint:NSMakePoint(left,mid+half)];arrow.lineWidth=1.5;arrow.lineCapStyle=NSLineCapStyleRound;arrow.lineJoinStyle=NSLineJoinStyleRound;[[self.config.foreground colorWithAlphaComponent:self.config->tabEdgeOpacity]setStroke];[arrow stroke];}
@end

static void TAnimateCenterReveal(NSView *view,CFTimeInterval duration,CGFloat radius,NSString *key,dispatch_block_t completion) {
    if(!view||NSIsEmptyRect(view.bounds)){if(completion)completion();return;}
    [view layoutSubtreeIfNeeded];
    view.wantsLayer=YES;
    [view.layer removeAnimationForKey:[key stringByAppendingString:@".fade"]];
    [view.layer removeAnimationForKey:[key stringByAppendingString:@".settle"]];
    CAShapeLayer *mask=[CAShapeLayer layer];mask.frame=view.bounds;mask.fillColor=NSColor.blackColor.CGColor;
    mask.actions=@{@"path":NSNull.null,@"position":NSNull.null,@"bounds":NSNull.null};
    NSRect endRect=view.bounds,startRect=NSMakeRect(NSMidX(endRect)-3,NSMidY(endRect)-3,6,6);
    CGPathRef start=CGPathCreateWithRoundedRect(NSRectToCGRect(startRect),3,3,NULL);
    CGPathRef end=CGPathCreateWithRoundedRect(NSRectToCGRect(endRect),radius,radius,NULL);
    mask.path=end;view.layer.mask=mask;
    CABasicAnimation *reveal=[CABasicAnimation animationWithKeyPath:@"path"];reveal.fromValue=(__bridge id)start;reveal.toValue=(__bridge id)end;reveal.duration=duration;reveal.timingFunction=[CAMediaTimingFunction functionWithControlPoints:0.16f :1.0f :0.3f :1.0f];[mask addAnimation:reveal forKey:key];
    CGPathRelease(start);CGPathRelease(end);
    __weak NSView *weakView=view;dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)((duration+0.02)*NSEC_PER_SEC)),dispatch_get_main_queue(),^{NSView *strongView=weakView;if(strongView.layer.mask==mask)strongView.layer.mask=nil;if(completion)completion();});
}

static CGFloat TScreenAlignedValue(CGFloat value,CGFloat scale) {return round(value*MAX(1,scale))/MAX(1,scale);}
static NSRect TUsableScreenFrame(NSRect visibleFrame,CGFloat inset,CGFloat scale) {
    CGFloat horizontal=MIN(MAX(0,inset),MAX(0,(NSWidth(visibleFrame)-320)/2)),vertical=MIN(MAX(0,inset),MAX(0,(NSHeight(visibleFrame)-200)/2));
    NSRect frame=NSInsetRect(visibleFrame,horizontal,vertical);frame.origin.x=TScreenAlignedValue(frame.origin.x,scale);frame.origin.y=TScreenAlignedValue(frame.origin.y,scale);frame.size.width=MAX(1,TScreenAlignedValue(NSMaxX(visibleFrame)-horizontal-frame.origin.x,scale));frame.size.height=MAX(1,TScreenAlignedValue(NSMaxY(visibleFrame)-vertical-frame.origin.y,scale));return frame;
}
static NSRect TConstrainWindowFrame(NSRect frame,NSRect usable,NSSize minimum,CGFloat scale) {
    frame.size.width=MIN(NSWidth(usable),MAX(MIN(minimum.width,NSWidth(usable)),NSWidth(frame)));frame.size.height=MIN(NSHeight(usable),MAX(MIN(minimum.height,NSHeight(usable)),NSHeight(frame)));
    frame.origin.x=MIN(MAX(NSMinX(usable),frame.origin.x),NSMaxX(usable)-NSWidth(frame));frame.origin.y=MIN(MAX(NSMinY(usable),frame.origin.y),NSMaxY(usable)-NSHeight(frame));
    frame.origin.x=TScreenAlignedValue(frame.origin.x,scale);frame.origin.y=TScreenAlignedValue(frame.origin.y,scale);frame.size.width=TScreenAlignedValue(frame.size.width,scale);frame.size.height=TScreenAlignedValue(frame.size.height,scale);return frame;
}
static NSRect TInitialWindowFrameForScreen(NSRect visibleFrame,NSSize configured,NSSize minimum,CGFloat inset,CGFloat scale) {
    NSRect usable=TUsableScreenFrame(visibleFrame,inset,scale);CGFloat width=MAX(configured.width,floor(NSWidth(usable)*0.84)),height=MAX(configured.height,floor(NSHeight(usable)*0.82));NSRect frame=NSMakeRect(NSMidX(usable)-width/2,NSMidY(usable)-height/2,width,height);return TConstrainWindowFrame(frame,usable,minimum,scale);
}
static NSRect TRemapWindowFrameToScreen(NSRect frame,NSRect previousVisible,NSRect nextVisible,NSSize minimum,CGFloat inset,CGFloat scale) {
    if(NSWidth(previousVisible)<1||NSHeight(previousVisible)<1)return TInitialWindowFrameForScreen(nextVisible,frame.size,minimum,inset,scale);NSRect previous=TUsableScreenFrame(previousVisible,inset,scale),next=TUsableScreenFrame(nextVisible,inset,scale);
    CGFloat width=NSWidth(frame)*NSWidth(next)/NSWidth(previous),height=NSHeight(frame)*NSHeight(next)/NSHeight(previous);NSPoint center=NSMakePoint(NSMidX(frame),NSMidY(frame));NSRect mapped=NSMakeRect(center.x-width/2,center.y-height/2,width,height);return TConstrainWindowFrame(mapped,next,minimum,scale);
}

@interface TTerminalWindow : NSWindow
@end
@implementation TTerminalWindow
- (BOOL)canBecomeKeyWindow {return YES;}
- (BOOL)canBecomeMainWindow {return YES;}
@end

@interface TWindowController : NSWindowController <NSWindowDelegate>
@property TTerminalView *terminal;
@property NSMutableArray<TTerminalView *> *terminals;
@property TConfig *config;
@property TExtensionHost *extensions;
- (instancetype)initWithConfig:(TConfig *)config extensions:(TExtensionHost *)extensions;
- (instancetype)initWithConfig:(TConfig *)config extensions:(TExtensionHost *)extensions directory:(NSString *)directory command:(NSString *)command;
- (void)addTab;
- (TTerminalView *)addTabWithDirectory:(NSString *)directory command:(NSString *)command;
- (void)addCommandTTerminal;
- (void)addSplitWithVerticalDivider:(BOOL)verticalDivider;
- (TTerminalView *)addSplitWithVerticalDivider:(BOOL)verticalDivider directory:(NSString *)directory command:(NSString *)command;
- (void)focusAdjacentSplit:(NSInteger)direction;
- (void)closeTab;
- (void)selectTabNumber:(NSInteger)number;
- (BOOL)focusAutomationTab:(NSInteger)number;
- (BOOL)focusAutomationPane:(NSInteger)number;
- (NSArray<TTerminalView *> *)terminalsInGroupOfTerminal:(TTerminalView *)terminal;
- (NSDictionary *)automationStatus;
- (void)reloadConfig;
- (void)routeKeyEvent:(NSEvent *)event;
- (BOOL)captureKeybindingEvent:(NSEvent *)event;
- (TTerminalView *)terminalAtRootPoint:(NSPoint)point;
- (BOOL)routeScrollEvent:(NSEvent *)event;
- (void)animateLaunchReveal;
- (BOOL)executeExtensionNamed:(NSString *)name query:(NSString *)query;
- (TTerminalView *)newTerminal;
- (TTerminalView *)newTerminalDeferred:(BOOL)deferred;
- (NSArray<NSValue *> *)hyprlandFrames;
- (void)layoutTabs;
- (BOOL)moveLayoutPositionOfTerminal:(TTerminalView *)first toTerminal:(TTerminalView *)second;
- (void)handleDisplayParametersChanged;
@end

@implementation TWindowController { NSString *_cwd; NSView *_root; NSVisualEffectView *_effect; NSView *_tileSurface; CAShapeLayer *_tileSurfaceLayer; TTabRailView *_tabRail; TTabEdgeView *_tabEdge; NSMutableArray<TTabButton *> *_tabButtons; NSMutableArray<TTerminalView *> *_hyprlandRootOrder; BOOL _animateTabLayout; BOOL _hyprlandApplied,_adjustingScreenFrame; NSRect _preHyprlandFrame,_preHyprlandVisibleFrame,_lastScreenVisibleFrame; TTerminalView *_draggingTerminal; TTerminalView *_dragPositionTarget; NSPoint _dragOffset; TTerminalView *_enteringTerminal; NSTimer *_tabHideTimer; NSTrackingArea *_tabHoverArea; NSRect _tabRailTargetFrame; BOOL _tabRailVisible; BOOL _mouseInTabArea; BOOL _revealRailAfterLayout; }
- (instancetype)initWithConfig:(TConfig *)config extensions:(TExtensionHost *)extensions {return [self initWithConfig:config extensions:extensions directory:nil command:nil];}
- (instancetype)initWithConfig:(TConfig *)config extensions:(TExtensionHost *)extensions directory:(NSString *)directory command:(NSString *)command {
    if((self=[super initWithWindow:nil])){_config=config;_extensions=extensions;_terminals=[NSMutableArray array];_tabButtons=[NSMutableArray array];
        TTerminalView *terminal=[self newTerminalDeferred:!config.hyprlandLayout];terminal.launchDirectory=directory;[_terminals addObject:terminal];[terminal startShell];if(command.length)[self sendAutomationCommand:command toTerminal:terminal];self.terminal=terminal;self.extensions.activeTerminal=terminal;
        NSWindow *window=[[TTerminalWindow alloc]initWithContentRect:NSMakeRect(0,0,config->initialWindowWidth,config->initialWindowHeight) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable|NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];self.window=window;
        window.delegate=(id)self;window.title=@"Termatica";window.titleVisibility=NSWindowTitleHidden;window.titlebarAppearsTransparent=YES;window.styleMask|=NSWindowStyleMaskFullSizeContentView;window.minSize=NSMakeSize(config->minimumWindowWidth,config->minimumWindowHeight);window.tabbingMode=NSWindowTabbingModeDisallowed;window.movableByWindowBackground=NO;window.restorable=NO;NSScreen *launchScreen=NSApp.keyWindow.screen?:NSScreen.mainScreen?:NSScreen.screens.firstObject;if(launchScreen){CGFloat scale=launchScreen.backingScaleFactor?:1;_lastScreenVisibleFrame=launchScreen.visibleFrame;[window setFrame:TInitialWindowFrameForScreen(launchScreen.visibleFrame,NSMakeSize(config->initialWindowWidth,config->initialWindowHeight),window.minSize,config.screenInset,scale) display:NO];}else [window center];
        _root=[[NSView alloc]initWithFrame:window.contentView.bounds];_root.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;window.contentView=_root;
        _tileSurface=[[NSView alloc]initWithFrame:_root.bounds];_tileSurface.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;_tileSurface.wantsLayer=YES;_tileSurface.hidden=YES;_tileSurfaceLayer=[CAShapeLayer layer];_tileSurfaceLayer.actions=@{@"path":NSNull.null,@"fillColor":NSNull.null,@"position":NSNull.null,@"bounds":NSNull.null};[_tileSurface.layer addSublayer:_tileSurfaceLayer];[_root addSubview:_tileSurface];
        _tabRail=[[TTabRailView alloc]initWithFrame:NSZeroRect];_tabRail.config=config;_tabRail.wantsLayer=YES;__weak typeof(self) railWeakSelf=self;_tabRail.scrollTabs=^(NSInteger direction){__strong typeof(railWeakSelf) self=railWeakSelf;if(!self||!self.terminals.count)return;NSUInteger current=[self.terminals indexOfObject:self.terminal];if(current==NSNotFound)current=0;NSInteger next=((NSInteger)current+direction+(NSInteger)self.terminals.count)%(NSInteger)self.terminals.count;[self selectTabNumber:next+1];};[_root addSubview:_tabRail];
        _tabEdge=[[TTabEdgeView alloc]initWithFrame:NSZeroRect];_tabEdge.config=config;_tabEdge.wantsLayer=YES;_tabEdge.hidden=YES;_tabEdge.alphaValue=0;[_root addSubview:_tabEdge positioned:NSWindowAbove relativeTo:nil];
        for(TTerminalView *terminal in _terminals)[_root addSubview:terminal positioned:NSWindowBelow relativeTo:_tabRail];
        [self rebuildTabs];[self layoutTabs];[self focusTerminal:self.terminal];
        [self applyAppearance];
        NSArray<TTerminalView *> *initialTerminals=[_terminals copy];__weak typeof(self) weakSelf=self;dispatch_async(dispatch_get_main_queue(),^{__strong typeof(weakSelf) self=weakSelf;if(!self)return;for(TTerminalView *terminal in initialTerminals)if([self->_terminals containsObject:terminal])[terminal preparePresentation];[self layoutTabs];if(self.terminal)[self focusTerminal:self.terminal];});
    }return self;
}
- (TTerminalView *)rootTerminalForTerminal:(TTerminalView *)terminal {TTerminalView *root=terminal;NSUInteger depth=0;while(root.splitAnchor&&[_terminals containsObject:root.splitAnchor]&&depth++<_terminals.count)root=root.splitAnchor;return root;}
- (NSArray<TTerminalView *> *)terminalsInGroupOfTerminal:(TTerminalView *)terminal {TTerminalView *root=[self rootTerminalForTerminal:terminal];if(!root)return @[];NSMutableArray<TTerminalView *> *group=[NSMutableArray array];for(TTerminalView *item in _terminals)if([self rootTerminalForTerminal:item]==root)[group addObject:item];return group;}
- (NSArray<TTerminalView *> *)visibleLayoutTerminals {return self.config.hyprlandLayout?[_terminals copy]:[self terminalsInGroupOfTerminal:self.terminal];}
- (BOOL)usesTiledLayout {return self.config.hyprlandLayout?_terminals.count>1:[self terminalsInGroupOfTerminal:self.terminal].count>1;}
- (BOOL)requiresStableTiledCompositing {return [self usesTiledLayout]&&(self.config.backgroundOpacity<0.999||self.config.windowOpacity<0.999||(self.config.blur&&self.config.hyprlandBlur));}
- (BOOL)tabRailAvailable {return _terminals.count>1&&!self.config.hyprlandLayout;}
- (BOOL)animationsEnabled {return self.config.tabAnimations&&!NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;}
- (CFTimeInterval)animationDuration:(CFTimeInterval)duration {return duration/MAX(0.25,self.config.animationSpeed);}
- (void)updateTerminalTabInsets {for(TTerminalView *terminal in _terminals)if(terminal.leadingOverlayInset!=0){terminal.leadingOverlayInset=0;[terminal resizeGrid];[terminal setNeedsDisplay:YES];}}
- (void)suppressTabRail {
    [_tabHideTimer invalidate];_tabHideTimer=nil;if(_tabHoverArea){[_root removeTrackingArea:_tabHoverArea];_tabHoverArea=nil;}_tabRailVisible=NO;_revealRailAfterLayout=NO;_tabRailTargetFrame=NSZeroRect;_tabRail.hidden=YES;_tabRail.alphaValue=0;_tabEdge.hidden=YES;_tabEdge.alphaValue=0;
}
- (void)updateTabHoverArea {
    if(_tabHoverArea){[_root removeTrackingArea:_tabHoverArea];_tabHoverArea=nil;}if(![self tabRailAvailable])return;
    CGFloat peek=self.config->tabCollapsedPeek,edgeHeight=MAX(20,self.config->tabMaximumHeight);NSRect edge=NSMakeRect(0,NSMaxY(_tabRailTargetFrame)-edgeHeight,MAX(4,peek+3),edgeHeight);_tabEdge.frame=edge;NSRect hover=NSUnionRect(_tabRailTargetFrame,edge);hover=NSInsetRect(hover,-self.config->tabRailMargin*0.75,-self.config->tabRailMargin*0.75);_tabHoverArea=[[NSTrackingArea alloc]initWithRect:hover options:NSTrackingMouseEnteredAndExited|NSTrackingActiveInKeyWindow owner:self userInfo:nil];[_root addTrackingArea:_tabHoverArea];
}
- (void)scheduleTabRailHide {
    [_tabHideTimer invalidate];_tabHideTimer=nil;if(!self.config.tabAutoHide||!_tabRailVisible||![self tabRailAvailable])return;__weak typeof(self) weakSelf=self;_tabHideTimer=[NSTimer timerWithTimeInterval:self.config.tabHideDelay repeats:NO block:^(NSTimer *timer){__strong typeof(weakSelf) self=weakSelf;if(self)[self hideTabRail];}];[NSRunLoop.mainRunLoop addTimer:_tabHideTimer forMode:NSRunLoopCommonModes];
}
- (void)revealTabRail {
    if(![self tabRailAvailable]||NSIsEmptyRect(_tabRailTargetFrame)){[self suppressTabRail];return;}[_tabHideTimer invalidate];_tabHideTimer=nil;BOOL wasVisible=_tabRailVisible,animated=[self animationsEnabled];_tabRailVisible=YES;[self updateTerminalTabInsets];[_tabRail.layer removeAllAnimations];[_tabEdge.layer removeAllAnimations];_tabRail.hidden=NO;if(!wasVisible){NSRect start=animated?NSOffsetRect(_tabRailTargetFrame,-6,0):_tabRailTargetFrame;_tabRail.frame=start;_tabRail.alphaValue=animated?0.65:1;}_tabEdge.hidden=NO;CAMediaTimingFunction *settle=[CAMediaTimingFunction functionWithControlPoints:0.16f :1.0f :0.3f :1.0f];[NSAnimationContext runAnimationGroup:^(NSAnimationContext *context){context.duration=animated?[self animationDuration:self.config->terminalAnimationDuration]:0;context.timingFunction=settle;_tabRail.animator.frame=_tabRailTargetFrame;_tabRail.animator.alphaValue=1;_tabEdge.animator.alphaValue=0;} completionHandler:^{if(self->_tabRailVisible)self->_tabEdge.hidden=YES;}];[self scheduleTabRailHide];
}
- (void)hideTabRail {
    if(!_tabRailVisible||_terminals.count<2)return;if(_mouseInTabArea){[self scheduleTabRailHide];return;}[_tabHideTimer invalidate];_tabHideTimer=nil;BOOL animated=[self animationsEnabled];_tabRailVisible=NO;NSRect collapsed=_tabRailTargetFrame;collapsed.origin.x=-NSWidth(collapsed)+self.config->tabCollapsedPeek;NSRect exitFrame=animated?NSOffsetRect(_tabRailTargetFrame,-6,0):collapsed;_tabEdge.hidden=NO;_tabEdge.alphaValue=0;[_tabRail.layer removeAllAnimations];[_tabEdge.layer removeAllAnimations];CAMediaTimingFunction *settle=[CAMediaTimingFunction functionWithControlPoints:0.16f :1.0f :0.3f :1.0f];[NSAnimationContext runAnimationGroup:^(NSAnimationContext *context){context.duration=animated?[self animationDuration:self.config->terminalAnimationDuration]:0;context.timingFunction=settle;_tabRail.animator.frame=exitFrame;_tabRail.animator.alphaValue=0;_tabEdge.animator.alphaValue=self.config->tabEdgeOpacity;} completionHandler:^{if(!self->_tabRailVisible){self->_tabRail.hidden=YES;self->_tabRail.frame=collapsed;[self updateTerminalTabInsets];}}];
}
- (void)mouseEntered:(NSEvent *)event {if(event.trackingArea==_tabHoverArea){_mouseInTabArea=YES;[self revealTabRail];}}
- (void)mouseExited:(NSEvent *)event {if(event.trackingArea==_tabHoverArea){_mouseInTabArea=NO;[self scheduleTabRailHide];}}
- (void)assignFrame:(NSRect)frame toTerminal:(TTerminalView *)terminal frames:(NSMutableArray<NSValue *> *)frames {
    NSUInteger index=[_terminals indexOfObject:terminal];if(index==NSNotFound)return;
    NSMutableArray<TTerminalView *> *children=[NSMutableArray array];for(TTerminalView *item in _terminals)if(item.splitAnchor==terminal)[children addObject:item];
    NSRect own=frame;
    for(TTerminalView *child in children){BOOL vertical=child.verticalSplit,before=child.splitBefore;CGFloat extent=vertical?NSWidth(own):NSHeight(own),gap=MIN(self.config.tileGap,MAX(0,extent-2)),half=MAX(1,floor((extent-gap)/2));NSRect childFrame=own;if(vertical){if(before){childFrame.size.width=half;own.origin.x=NSMinX(own)+half+gap;own.size.width=MAX(1,extent-gap-half);}else{own.size.width=half;childFrame.origin.x=NSMaxX(own)+gap;childFrame.size.width=MAX(1,extent-gap-half);}}else{if(before){childFrame.origin.y=NSMaxY(own)-half;childFrame.size.height=half;own.size.height=MAX(1,extent-gap-half);}else{own.origin.y=NSMaxY(own)-half;own.size.height=half;childFrame.size.height=MAX(1,extent-gap-half);}}[self assignFrame:childFrame toTerminal:child frames:frames];}
    frames[index]=[NSValue valueWithRect:own];
}
- (NSArray<TTerminalView *> *)orderedHyprlandRoots {
    NSMutableArray<TTerminalView *> *roots=[NSMutableArray array];for(TTerminalView *item in _terminals)if([self rootTerminalForTerminal:item]==item)[roots addObject:item];
    if(!_hyprlandRootOrder)_hyprlandRootOrder=[NSMutableArray array];NSIndexSet *stale=[_hyprlandRootOrder indexesOfObjectsPassingTest:^BOOL(TTerminalView *item,NSUInteger index,BOOL *stop){return ![roots containsObject:item];}];if(stale.count)[_hyprlandRootOrder removeObjectsAtIndexes:stale];for(TTerminalView *root in roots)if(![_hyprlandRootOrder containsObject:root])[_hyprlandRootOrder addObject:root];return [_hyprlandRootOrder copy];
}
- (NSArray<NSValue *> *)hyprlandFrames {
    CGFloat w=_root.bounds.size.width,h=_root.bounds.size.height,gap=self.config.tileGap;
    NSUInteger count=_terminals.count;
    NSMutableArray<NSValue *> *frames=[NSMutableArray arrayWithCapacity:count];for(NSUInteger i=0;i<count;i++)[frames addObject:[NSValue valueWithRect:NSZeroRect]];
    NSMutableArray<TTerminalView *> *roots=[NSMutableArray array];
    if(self.config.hyprlandLayout)[roots addObjectsFromArray:[self orderedHyprlandRoots]];
    else{TTerminalView *root=[self rootTerminalForTerminal:self.terminal];if(root)[roots addObject:root];}
    NSUInteger columns=roots.count>1?(NSUInteger)ceil(sqrt((double)roots.count)):1,rows=roots.count>1?(NSUInteger)ceil((double)roots.count/columns):1;
    CGFloat scale=self.window.screen.backingScaleFactor?:NSScreen.mainScreen.backingScaleFactor?:1,usableHeight=MAX(1,h-gap*(rows-1)),cellHeight=usableHeight/rows;
    for(NSUInteger i=0;i<roots.count;i++){NSUInteger row=i/columns,column=i%columns,countInRow=MIN(columns,roots.count-row*columns);CGFloat usableWidth=MAX(1,w-gap*(countInRow-1)),cellWidth=usableWidth/countInRow,x0=column*(cellWidth+gap),x1=x0+cellWidth,top=row*(cellHeight+gap),bottom=top+cellHeight;x0=round(x0*scale)/scale;x1=round(x1*scale)/scale;top=round(top*scale)/scale;bottom=round(bottom*scale)/scale;[self assignFrame:NSMakeRect(x0,h-bottom,MAX(1,x1-x0),MAX(1,bottom-top)) toTerminal:roots[i] frames:frames];}
    return frames;
}
- (BOOL)moveLayoutPositionOfTerminal:(TTerminalView *)first toTerminal:(TTerminalView *)second {
    if(!first||!second||first==second||![_terminals containsObject:first]||![_terminals containsObject:second])return NO;TTerminalView *firstRoot=[self rootTerminalForTerminal:first],*secondRoot=[self rootTerminalForTerminal:second];
    if(self.config.hyprlandLayout&&firstRoot&&secondRoot&&firstRoot!=secondRoot){NSMutableArray<TTerminalView *> *order=[[self orderedHyprlandRoots] mutableCopy];NSUInteger source=[order indexOfObject:firstRoot],destination=[order indexOfObject:secondRoot];if(source==NSNotFound||destination==NSNotFound)return NO;[order removeObjectAtIndex:source];[order insertObject:firstRoot atIndex:MIN(destination,order.count)];_hyprlandRootOrder=order;return YES;}
    if(first.splitAnchor==second){first.splitBefore=!first.splitBefore;return YES;}
    if(second.splitAnchor==first){second.splitBefore=!second.splitBefore;return YES;}
    return NO;
}
- (void)updateEffectMask {
    if(!_effect)return;
    [CATransaction begin];[CATransaction setDisableActions:YES];
    if(![self usesTiledLayout]){_effect.layer.mask=nil;[CATransaction commit];return;}
    CAShapeLayer *mask=[_effect.layer.mask isKindOfClass:CAShapeLayer.class]?(CAShapeLayer *)_effect.layer.mask:[CAShapeLayer layer];mask.actions=@{@"path":NSNull.null,@"position":NSNull.null,@"bounds":NSNull.null,@"frame":NSNull.null,@"fillColor":NSNull.null};
    CGMutablePathRef path=CGPathCreateMutable();
    for(TTerminalView *terminal in [self visibleLayoutTerminals])CGPathAddRoundedRect(path,NULL,NSRectToCGRect(terminal.frame),self.config->tileCornerRadius,self.config->tileCornerRadius);
    mask.frame=_effect.bounds;mask.path=path;mask.fillColor=NSColor.blackColor.CGColor;_effect.layer.mask=mask;[CATransaction commit];CGPathRelease(path);
}
- (void)beginDraggingTerminal:(TTerminalView *)terminal event:(NSEvent *)event {
    if(![self usesTiledLayout]||![_terminals containsObject:terminal])return;
    [self focusTerminal:terminal];_draggingTerminal=terminal;_dragPositionTarget=nil;
    NSPoint point=[_root convertPoint:event.locationInWindow fromView:nil];_dragOffset=NSMakePoint(point.x-NSMinX(terminal.frame),point.y-NSMinY(terminal.frame));
    terminal.autoresizingMask=NSViewNotSizable;terminal.wantsLayer=YES;[terminal.layer removeAllAnimations];terminal.layer.zPosition=20;terminal.layer.borderWidth=1.5;terminal.layer.borderColor=[self.config.accent colorWithAlphaComponent:0.82].CGColor;[_root addSubview:terminal positioned:NSWindowAbove relativeTo:nil];
}
- (void)dragTerminal:(TTerminalView *)terminal event:(NSEvent *)event {
    if(terminal!=_draggingTerminal)return;
    NSPoint point=[_root convertPoint:event.locationInWindow fromView:nil];NSRect frame=terminal.frame;
    frame.origin.x=MAX(0,MIN(_root.bounds.size.width-frame.size.width,point.x-_dragOffset.x));frame.origin.y=MAX(0,MIN(_root.bounds.size.height-frame.size.height,point.y-_dragOffset.y));[terminal setFrameOrigin:frame.origin];
    NSArray<NSValue *> *slots=[self hyprlandFrames];NSSet<TTerminalView *> *visible=[NSSet setWithArray:[self visibleLayoutTerminals]];
    TTerminalView *target=nil;CGFloat bestOverlap=0;
    for(NSUInteger index=0;index<_terminals.count&&index<slots.count;index++){
        TTerminalView *candidate=_terminals[index];if(candidate==terminal||![visible containsObject:candidate])continue;NSRect slot=slots[index].rectValue;if(NSIsEmptyRect(slot))continue;
        if(NSPointInRect(point,slot)){target=candidate;break;}
        NSRect overlap=NSIntersectionRect(frame,slot);CGFloat area=NSIsEmptyRect(overlap)?0:NSWidth(overlap)*NSHeight(overlap);if(area>bestOverlap){bestOverlap=area;target=candidate;}
    }
    if(target&&target!=_dragPositionTarget){
        if([self moveLayoutPositionOfTerminal:terminal toTerminal:target]){_dragPositionTarget=target;_animateTabLayout=YES;[self layoutTabs];}
    }else if(!target){
        _dragPositionTarget=nil;
    }
    [self updateEffectMask];
}
- (void)endDraggingTerminal:(TTerminalView *)terminal event:(NSEvent *)event {
    if(terminal!=_draggingTerminal)return;terminal.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;terminal.layer.zPosition=0;terminal.layer.borderWidth=0;terminal.layer.borderColor=nil;_draggingTerminal=nil;_dragPositionTarget=nil;_animateTabLayout=YES;[self layoutTabs];[self focusTerminal:terminal];
}
- (TTerminalView *)newTerminal {
    return [self newTerminalDeferred:NO];
}
- (TTerminalView *)newTerminalDeferred:(BOOL)deferred {
    // A zero-sized view clamps to 2x2 before forkpty, wrapping the first prompt.
    // Seed the grid from the existing pane or configured window until layout.
    NSRect initial=self.terminal.bounds;
    if(NSIsEmptyRect(initial))initial=NSMakeRect(0,0,self.config->initialWindowWidth,self.config->initialWindowHeight);
    TTerminalView *terminal=[[TTerminalView alloc]initWithFrame:initial config:self.config deferPresentation:deferred];terminal.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;__weak typeof(self) weakSelf=self;__weak TTerminalView *weakTerminal=terminal;terminal.titleChanged=^(NSString *title){__strong typeof(weakSelf) self=weakSelf;if(self&&self.terminal==weakTerminal)self.window.title=title.length?title:@"Termatica";};terminal.cwdChanged=^(NSString *cwd){__strong typeof(weakSelf) self=weakSelf;if(self&&self.terminal==weakTerminal)self->_cwd=cwd;};terminal.focused=^{__strong typeof(weakSelf) self=weakSelf;if(self&&weakTerminal)[self focusTerminal:weakTerminal];};terminal.tileDragBegan=^(TTerminalView *tile,NSEvent *event){__strong typeof(weakSelf) self=weakSelf;if(self)[self beginDraggingTerminal:tile event:event];};terminal.tileDragMoved=^(TTerminalView *tile,NSEvent *event){__strong typeof(weakSelf) self=weakSelf;if(self)[self dragTerminal:tile event:event];};terminal.tileDragEnded=^(TTerminalView *tile,NSEvent *event){__strong typeof(weakSelf) self=weakSelf;if(self)[self endDraggingTerminal:tile event:event];};terminal.accessibilityHelp=@"Command-drag, or drag from the top padding, to rearrange the visible terminal panes.";terminal.splitShortcut=^{__strong typeof(weakSelf) self=weakSelf;if(self)[self addSplitWithVerticalDivider:NO];};terminal.verticalSplitShortcut=^{__strong typeof(weakSelf) self=weakSelf;if(self)[self addSplitWithVerticalDivider:YES];};terminal.nextSplitShortcut=^{__strong typeof(weakSelf) self=weakSelf;if(self)[self focusAdjacentSplit:1];};terminal.prevSplitShortcut=^{__strong typeof(weakSelf) self=weakSelf;if(self)[self focusAdjacentSplit:-1];};return terminal;
}
- (void)focusAdjacentSplit:(NSInteger)direction {NSArray<TTerminalView *> *group=[self visibleLayoutTerminals];if(group.count<2)return;NSUInteger index=[group indexOfObject:self.terminal];if(index==NSNotFound)index=0;NSInteger next=((NSInteger)index+direction+(NSInteger)group.count)%(NSInteger)group.count;[self focusTerminal:group[(NSUInteger)next]];}
- (void)updateTabSelectionAnimated:(BOOL)animated {NSUInteger active=[_terminals indexOfObject:self.terminal];for(NSUInteger i=0;i<_tabButtons.count;i++){TTabButton *button=_tabButtons[i];BOOL selected=i==active;if(button.selectedTab!=selected){button.selectedTab=selected;[button applyStyleAnimated:animated];}}if([self tabRailAvailable])[self revealTabRail];}
- (void)focusTerminal:(TTerminalView *)terminal {if(!terminal||![_terminals containsObject:terminal])return;if(self.terminal!=terminal){TTerminalView *oldRoot=[self rootTerminalForTerminal:self.terminal];BOOL wasTiled=[self usesTiledLayout];self.terminal=terminal;_cwd=[terminal workingDirectory];TTerminalView *nextRoot=[self rootTerminalForTerminal:terminal];BOOL nowTiled=[self usesTiledLayout];if(wasTiled!=nowTiled)[self applyAppearance];else if(oldRoot!=nextRoot){[self rebuildTabs];[self layoutTabs];}else [self updateTabSelectionAnimated:YES];}for(TTerminalView *item in _terminals)item.activeTerminal=NO;[self.window displayIfNeeded];BOOL accepted=[self.window makeFirstResponder:terminal];terminal.activeTerminal=accepted&&self.window.firstResponder==terminal;self.extensions.activeTerminal=terminal;[terminal setNeedsDisplay:YES];TLog(@"cursor owner terminal=%lu responder=%@ key=%@",(unsigned long)([_terminals indexOfObject:terminal]+1),terminal.activeTerminal?@"yes":@"no",self.window.isKeyWindow?@"yes":@"no");}
- (void)animateLaunchReveal {
    if(![self animationsEnabled]||!self.config->launchMotion)return;
    // Keep the whole viewport readable while the window settles.
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context){
        context.duration=[self animationDuration:self.config->launchAnimationDuration];
        [self.window.animator setAlphaValue:self.config.windowOpacity];
    } completionHandler:nil];
}
- (void)animateNewTerminal:(TTerminalView *)terminal {
    if(![self animationsEnabled])return;CAMediaTimingFunction *ease=[CAMediaTimingFunction functionWithControlPoints:0.16f :1.0f :0.3f :1.0f];
    if([self usesTiledLayout]){if([self requiresStableTiledCompositing]){terminal.layer.mask=nil;[terminal.layer removeAnimationForKey:@"termatica.hypr.snap"];}else TAnimateCenterReveal(terminal,[self animationDuration:self.config->terminalAnimationDuration],self.config->tileCornerRadius,@"termatica.terminal.center",nil);return;}
    terminal.layer.mask=nil;[terminal.layer removeAllAnimations];[terminal releaseAnimationLayer];NSUInteger index=[_terminals indexOfObject:terminal];if(_tabButtons.count>1&&index!=NSNotFound&&index<_tabButtons.count){TTabButton *button=_tabButtons[index];[button.layer removeAllAnimations];CABasicAnimation *move=[CABasicAnimation animationWithKeyPath:@"transform.translation.x"];move.fromValue=@(-3);move.toValue=@0;move.duration=[self animationDuration:self.config->layoutAnimationDuration];move.timingFunction=ease;[button.layer addAnimation:move forKey:@"termatica.tab.add.move"];CABasicAnimation *fade=[CABasicAnimation animationWithKeyPath:@"opacity"];fade.fromValue=@0.65;fade.toValue=@1;fade.duration=[self animationDuration:self.config->layoutAnimationDuration];fade.timingFunction=ease;[button.layer addAnimation:fade forKey:@"termatica.tab.add.fade"];}
}
- (void)cancelTileAnimation {_enteringTerminal=nil;}
- (void)sendAutomationCommand:(NSString *)command toTerminal:(TTerminalView *)terminal {if(!command.length)return;dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{[terminal sendString:[command stringByAppendingString:@"\n"]];});}
- (void)addTab {[self addTabWithDirectory:nil command:nil];}
- (void)addCommandTTerminal {if(!self.config.hyprlandLayout){[self addTab];return;}TTerminalView *anchor=self.terminal;NSUInteger depth=0;while(anchor.splitAnchor&&[_terminals containsObject:anchor.splitAnchor]&&depth++<_terminals.count)anchor=anchor.splitAnchor;[self addSplitWithVerticalDivider:(depth%2)==0];}
- (TTerminalView *)addTabWithDirectory:(NSString *)directory command:(NSString *)command {[self cancelTileAnimation];BOOL animate=self.config->tabMotion&&_terminals.count>0&&_terminals.count<9,wasTiled=[self usesTiledLayout];TTerminalView *anchor=self.terminal,*anchorRoot=[self rootTerminalForTerminal:anchor],*terminal=[self newTerminal];terminal.launchDirectory=directory.length?directory:(anchor?[anchor workingDirectory]:_cwd);[terminal startShell];NSUInteger anchorIndex=[_terminals indexOfObject:anchor],insertionIndex=anchorIndex==NSNotFound?_terminals.count:anchorIndex+1;[_terminals insertObject:terminal atIndex:insertionIndex];if(self.config.hyprlandLayout){NSMutableArray<TTerminalView *> *order=[[self orderedHyprlandRoots] mutableCopy];[order removeObject:terminal];NSUInteger rootIndex=[order indexOfObject:anchorRoot];[order insertObject:terminal atIndex:rootIndex==NSNotFound?order.count:rootIndex+1];_hyprlandRootOrder=order;}[_root addSubview:terminal positioned:NSWindowBelow relativeTo:_tabRail];self.terminal=terminal;self.extensions.activeTerminal=terminal;_animateTabLayout=NO;if(wasTiled!=[self usesTiledLayout])[self applyAppearance];else{[self rebuildTabs];[self layoutTabs];}if(animate)[self animateNewTerminal:terminal];[self focusTerminal:terminal];[self sendAutomationCommand:command toTerminal:terminal];return terminal;}
- (void)addSplitWithVerticalDivider:(BOOL)verticalDivider {[self addSplitWithVerticalDivider:verticalDivider directory:nil command:nil];}
- (TTerminalView *)addSplitWithVerticalDivider:(BOOL)verticalDivider directory:(NSString *)directory command:(NSString *)command {[self cancelTileAnimation];TTerminalView *anchor=self.terminal;if(!anchor)return [self addTabWithDirectory:directory command:command];BOOL animate=self.config->splitMotion&&_terminals.count<9,wasTiled=[self usesTiledLayout];TTerminalView *terminal=[self newTerminal];terminal.launchDirectory=directory.length?directory:([anchor workingDirectory]?:_cwd);terminal.verticalSplit=verticalDivider;terminal.splitAnchor=anchor;[terminal startShell];NSUInteger index=[_terminals indexOfObject:anchor],insertionIndex=index==NSNotFound?_terminals.count:index+1;if(index!=NSNotFound){for(NSUInteger candidateIndex=index+1;candidateIndex<_terminals.count;candidateIndex++){TTerminalView *parent=_terminals[candidateIndex].splitAnchor;NSUInteger depth=0;while(parent&&depth++<_terminals.count){if(parent==anchor){insertionIndex=candidateIndex+1;break;}parent=parent.splitAnchor;}}}[_terminals insertObject:terminal atIndex:insertionIndex];if(animate&&[self animationsEnabled])_enteringTerminal=terminal;[_root addSubview:terminal positioned:NSWindowBelow relativeTo:_tabRail];self.terminal=terminal;self.extensions.activeTerminal=terminal;_animateTabLayout=animate;if(wasTiled!=[self usesTiledLayout])[self applyAppearance];else{[self rebuildTabs];[self layoutTabs];}[self focusTerminal:terminal];[self sendAutomationCommand:command toTerminal:terminal];return terminal;}
- (void)closeTab {[self cancelTileAnimation];TTerminalView *closing=self.terminal;if(!closing)return;if(_terminals.count<=1){[_terminals removeAllObjects];[_hyprlandRootOrder removeAllObjects];self.terminal=nil;self.extensions.activeTerminal=nil;[closing stopShellTerminating:YES];[closing removeFromSuperview];[self.window close];return;}BOOL wasTiled=[self usesTiledLayout],animate=_terminals.count<=9;NSUInteger index=[_terminals indexOfObject:closing],rootPosition=_hyprlandRootOrder?[_hyprlandRootOrder indexOfObject:closing]:NSNotFound;NSMutableArray<TTerminalView *> *children=[NSMutableArray array];for(TTerminalView *item in _terminals)if(item.splitAnchor==closing)[children addObject:item];TTerminalView *parent=closing.splitAnchor,*promoted=children.firstObject;if(!parent&&promoted){promoted.splitAnchor=nil;promoted.splitBefore=NO;for(NSUInteger i=1;i<children.count;i++)children[i].splitAnchor=promoted;}else for(TTerminalView *child in children)child.splitAnchor=parent;if(rootPosition!=NSNotFound){[_hyprlandRootOrder removeObject:closing];if(!parent&&promoted)[_hyprlandRootOrder insertObject:promoted atIndex:MIN(rootPosition,_hyprlandRootOrder.count)];}[_terminals removeObjectAtIndex:index];[closing stopShellTerminating:YES];[closing removeFromSuperview];self.terminal=promoted?:_terminals[MIN(index,_terminals.count-1)];self.extensions.activeTerminal=self.terminal;_animateTabLayout=animate;if(wasTiled!=[self usesTiledLayout])[self applyAppearance];else{[self rebuildTabs];[self layoutTabs];}[self focusTerminal:self.terminal];}
- (void)selectTabButton:(NSButton *)sender {[self selectTabNumber:sender.tag+1];}
- (void)selectTabNumber:(NSInteger)number {
    NSInteger index=number-1;if(index<0||index>=(NSInteger)_terminals.count)return;NSUInteger oldIndex=[_terminals indexOfObject:self.terminal];if((NSUInteger)index==oldIndex){[self focusTerminal:self.terminal];return;}
    TTerminalView *next=_terminals[(NSUInteger)index];[self focusTerminal:next];[self updateTabSelectionAnimated:[self animationsEnabled]];[next setNeedsDisplay:YES];
}
- (NSArray<TTerminalView *> *)automationRoots {NSMutableArray *roots=[NSMutableArray array];for(TTerminalView *terminal in _terminals)if([self rootTerminalForTerminal:terminal]==terminal)[roots addObject:terminal];return roots;}
- (BOOL)focusAutomationTab:(NSInteger)number {NSArray *roots=[self automationRoots];if(number<1||number>(NSInteger)roots.count)return NO;[self focusTerminal:roots[(NSUInteger)number-1]];return YES;}
- (BOOL)focusAutomationPane:(NSInteger)number {NSArray *panes=[self visibleLayoutTerminals];if(number<1||number>(NSInteger)panes.count)return NO;[self focusTerminal:panes[(NSUInteger)number-1]];return YES;}
- (NSDictionary *)automationStatus {NSArray *roots=[self automationRoots],*panes=[self visibleLayoutTerminals];NSUInteger activeRoot=[roots indexOfObject:[self rootTerminalForTerminal:self.terminal]],activePane=[panes indexOfObject:self.terminal];return @{@"tabs":@(roots.count),@"panes":@(panes.count),@"activeTab":@(activeRoot==NSNotFound?0:activeRoot+1),@"activePane":@(activePane==NSNotFound?0:activePane+1)};}
- (void)rebuildTabs {
    for(TTabButton *button in _tabButtons)[button removeFromSuperview];[_tabButtons removeAllObjects];_tabRail.tabCount=_terminals.count;
    if(![self tabRailAvailable]){[self suppressTabRail];TLog(@"tab count %lu, rail suppressed%@",(unsigned long)_terminals.count,self.config.hyprlandLayout?@" in Hyprland mode":@"");return;}
    _revealRailAfterLayout=YES;NSUInteger active=[_terminals indexOfObject:self.terminal];for(NSUInteger i=0;i<_terminals.count;i++){TTabButton *button=[[TTabButton alloc]initWithFrame:NSZeroRect];button.config=self.config;button.title=[NSString stringWithFormat:@"%lu",(unsigned long)i+1];button.target=self;button.action=@selector(selectTabButton:);button.tag=(NSInteger)i;button.selectedTab=i==active;button.accessibilityLabel=[NSString stringWithFormat:@"Terminal tab %lu",(unsigned long)i+1];[button applyStyleAnimated:NO];[_tabRail addSubview:button];[_tabButtons addObject:button];}[_root addSubview:_tabRail positioned:NSWindowAbove relativeTo:nil];[_root addSubview:_tabEdge positioned:NSWindowAbove relativeTo:nil];[_tabRail setNeedsDisplay:YES];TLog(@"tab count %lu, rail ready",(unsigned long)_terminals.count);
}
- (void)layoutTabs {
    CGFloat w=_root.bounds.size.width,h=_root.bounds.size.height;BOOL tile=[self usesTiledLayout],animate=_animateTabLayout&&[self animationsEnabled],stableTiledCompositing=[self requiresStableTiledCompositing];NSArray<NSValue *> *slots=tile?[self hyprlandFrames]:@[];NSSet<TTerminalView *> *visible=[NSSet setWithArray:[self visibleLayoutTerminals]];CAMediaTimingFunction *ease=[CAMediaTimingFunction functionWithControlPoints:0.11f :1.0f :0.2f :1.0f];TTerminalView *entering=_enteringTerminal;
    for(NSUInteger i=0;i<_terminals.count;i++){
        TTerminalView *terminal=_terminals[i];BOOL shown=[visible containsObject:terminal];NSRect target=tile?slots[i].rectValue:NSMakeRect(0,0,w,h),prior=terminal.frame;
        terminal.hidden=!shown;terminal.leadingOverlayInset=0;terminal.topContentInset=self.config.topBar?0:6;terminal.activeTerminal=shown&&terminal==self.terminal;
        if(terminal!=_draggingTerminal){terminal.frame=target;[terminal resizeGrid];}
        if(tile&&shown)TLog(@"tile %lu frame %.0f,%.0f %.0fx%.0f anchor %@",(unsigned long)i+1,target.origin.x,target.origin.y,target.size.width,target.size.height,terminal.splitAnchor?[NSString stringWithFormat:@"%lu",(unsigned long)[_terminals indexOfObject:terminal.splitAnchor]+1]:@"root");
        if(terminal==_draggingTerminal)continue;
        BOOL animateTerminal=shown&&tile&&animate&&!stableTiledCompositing&&(!entering||terminal==entering);
        terminal.wantsLayer=(shown&&tile)||animateTerminal||[terminal usesMetalRenderer];terminal.tiledRendering=shown&&tile;terminal.layer.cornerRadius=shown&&tile?self.config->tileCornerRadius:0;terminal.layer.masksToBounds=shown&&tile;[terminal.layer removeAnimationForKey:@"termatica.hypr.snap"];if(stableTiledCompositing)terminal.layer.mask=nil;
        if(animateTerminal&&NSWidth(prior)>0&&NSHeight(prior)>0&&!NSEqualRects(prior,target)){CGFloat dx=NSMidX(prior)-NSMidX(target),dy=NSMidY(prior)-NSMidY(target);CABasicAnimation *snap=[CABasicAnimation animationWithKeyPath:@"transform"];snap.fromValue=[NSValue valueWithCATransform3D:CATransform3DMakeTranslation(dx,dy,0)];snap.toValue=[NSValue valueWithCATransform3D:CATransform3DIdentity];snap.duration=[self animationDuration:self.config->layoutAnimationDuration];snap.timingFunction=ease;[terminal.layer addAnimation:snap forKey:@"termatica.hypr.snap"];}
    }
    CGMutablePathRef surfacePath=CGPathCreateMutable();NSUInteger surfaceCount=0;if(tile){for(TTerminalView *terminal in [self visibleLayoutTerminals])if(!terminal.hidden){CGPathAddRoundedRect(surfacePath,NULL,NSRectToCGRect(terminal.frame),self.config->tileCornerRadius,self.config->tileCornerRadius);surfaceCount++;}}else if(!NSIsEmptyRect(_root.bounds)){CGPathAddRect(surfacePath,NULL,NSRectToCGRect(_root.bounds));surfaceCount=1;}[CATransaction begin];[CATransaction setDisableActions:YES];_tileSurfaceLayer.frame=_tileSurface.bounds;_tileSurfaceLayer.path=surfacePath;_tileSurfaceLayer.fillColor=self.config.background.CGColor;_tileSurface.hidden=!surfaceCount;[CATransaction commit];CGPathRelease(surfacePath);
    if(entering&&animate&&!stableTiledCompositing&&![entering isHidden])TAnimateCenterReveal(entering,[self animationDuration:self.config->terminalAnimationDuration],self.config->tileCornerRadius,@"termatica.terminal.center",nil);
    [self cancelTileAnimation];
    [self updateEffectMask];
    if(![self tabRailAvailable]){_animateTabLayout=NO;[self suppressTabRail];[self updateTerminalTabInsets];return;}
    CGFloat margin=self.config->tabRailMargin,inset=self.config->tabButtonInset,topInset=MAX(self.config->tabMaximumHeight+margin*2,_root.safeAreaInsets.top+margin),available=MAX(1,h-topInset-margin),minimumItem=MAX(self.config->tabMinimumHeight,self.config->tabButtonFontSize+4);NSUInteger capacity=MAX((NSUInteger)1,(NSUInteger)floor(MAX(1,available-inset*2)/minimumItem)),visibleCount=MIN(_terminals.count,capacity),active=[_terminals indexOfObject:self.terminal],start=0;if(visibleCount<_terminals.count){NSUInteger half=visibleCount/2;start=active>half?active-half:0;if(start+visibleCount>_terminals.count)start=_terminals.count-visibleCount;}CGFloat itemHeight=MIN(self.config->tabMaximumHeight,floor(MAX(1,available-inset*2)/visibleCount));itemHeight=MAX(1,itemHeight);CGFloat railWidth=self.config.tabRailWidth,railHeight=MIN(available,inset*2+itemHeight*visibleCount);_tabRail.tabCount=visibleCount;_tabRailTargetFrame=NSMakeRect(margin,MAX(margin,h-topInset-railHeight-margin),railWidth,railHeight);NSUInteger visibleIndex=0;for(NSUInteger i=0;i<_tabButtons.count;i++){BOOL buttonVisible=i>=start&&i<start+visibleCount;_tabButtons[i].hidden=!buttonVisible;if(buttonVisible){CGFloat y=inset+(visibleCount-1-visibleIndex++)*itemHeight;_tabButtons[i].frame=NSMakeRect(inset,y,MAX(1,railWidth-inset*2),itemHeight);}}[self updateTabHoverArea];TLog(@"tab rail frame %.0f,%.0f %.0fx%.0f showing %lu/%lu",_tabRailTargetFrame.origin.x,_tabRailTargetFrame.origin.y,_tabRailTargetFrame.size.width,_tabRailTargetFrame.size.height,(unsigned long)visibleCount,(unsigned long)_terminals.count);BOOL reveal=_revealRailAfterLayout;_revealRailAfterLayout=NO;_animateTabLayout=NO;if(reveal)[self revealTabRail];else if(_tabRailVisible)_tabRail.frame=_tabRailTargetFrame;else{NSRect collapsed=_tabRailTargetFrame;collapsed.origin.x=-NSWidth(collapsed)+self.config->tabCollapsedPeek;_tabRail.frame=collapsed;}[_root addSubview:_tabRail positioned:NSWindowAbove relativeTo:nil];[_root addSubview:_tabEdge positioned:NSWindowAbove relativeTo:nil];[_tabRail setNeedsDisplay:YES];
}
- (void)windowDidResize:(NSNotification *)notification {[self layoutTabs];}
- (void)windowDidBecomeKey:(NSNotification *)notification {if(self.terminal){[self focusTerminal:self.terminal];[self.terminal startCursorBlink];}}
- (void)windowDidResignKey:(NSNotification *)notification {for(TTerminalView *terminal in _terminals){[terminal configureBlinkForVisibleWindow:NO];[terminal invalidateCursorPresentation];}}
- (void)adaptWindowToCurrentScreen {
    if(!self.window||!_root||!self.config||_adjustingScreenFrame||(self.window.styleMask&NSWindowStyleMaskFullScreen))return;NSScreen *screen=self.window.screen?:NSScreen.mainScreen;if(!screen)return;NSRect visible=screen.visibleFrame;if(NSWidth(visible)<320||NSHeight(visible)<200)return;CGFloat scale=screen.backingScaleFactor?:1;NSRect target;
    if(self.config.hyprlandLayout)target=TUsableScreenFrame(visible,self.config.screenInset,scale);
    else target=TRemapWindowFrameToScreen(self.window.frame,_lastScreenVisibleFrame,visible,self.window.minSize,self.config.screenInset,scale);
    _lastScreenVisibleFrame=visible;if(NSEqualRects(self.window.frame,target))return;_adjustingScreenFrame=YES;[self.window setFrame:target display:YES animate:NO];_adjustingScreenFrame=NO;[self layoutTabs];
}
- (void)handleDisplayParametersChanged {[self adaptWindowToCurrentScreen];for(TTerminalView *terminal in _terminals)[terminal recoverPresentationAfterLifecycleChange:@"display-parameters"];}
- (void)windowDidChangeScreen:(NSNotification *)notification {[self adaptWindowToCurrentScreen];for(TTerminalView *terminal in _terminals)[terminal recoverPresentationAfterLifecycleChange:@"window-screen"];}
- (void)windowDidChangeBackingProperties:(NSNotification *)notification {for(TTerminalView *terminal in _terminals)[terminal recoverPresentationAfterLifecycleChange:@"window-backing-scale"];}
- (void)windowDidChangeOcclusionState:(NSNotification *)notification {for(TTerminalView *terminal in _terminals)[terminal startCursorBlink];if(self.window.occlusionState&NSWindowOcclusionStateVisible)for(TTerminalView *terminal in _terminals)[terminal recoverPresentationAfterLifecycleChange:@"window-visible"];}
- (void)routeKeyEvent:(NSEvent *)event {if(self.terminal)[self.terminal keyDown:event];}
- (BOOL)captureKeybindingEvent:(NSEvent *)event {TTerminalView *focused=self.terminal;if([focused captureKeybindingEvent:event])return YES;for(TTerminalView *terminal in _terminals)if(terminal!=focused&&terminal.hasPendingKeybindingCapture&&[terminal captureKeybindingEvent:event])return YES;return NO;}
- (TTerminalView *)terminalAtRootPoint:(NSPoint)point {for(TTerminalView *terminal in _terminals.reverseObjectEnumerator)if(!terminal.hidden&&NSPointInRect(point,terminal.frame))return terminal;return _terminals.count==1?_terminals.firstObject:nil;}
- (BOOL)routeScrollEvent:(NSEvent *)event {
    NSPoint point=[_root convertPoint:event.locationInWindow fromView:nil];TTerminalView *target=[self terminalAtRootPoint:point];
    if(!target)return NO;
    NSUInteger index=[_terminals indexOfObject:target];TLog(@"wheel routed to terminal %lu at %.0f,%.0f",(unsigned long)index+1,point.x,point.y);
    [target scrollWheel:event];return YES;
}
- (void)applyAppearance {
    BOOL tiled=[self usesTiledLayout];
    BOOL wantsBlur=self.config.blur&&(!tiled||self.config.hyprlandBlur)&&getenv("TERMATICA_NO_BLUR")==NULL;
    BOOL opaque=self.config.backgroundOpacity>=0.999&&self.config.windowOpacity>=0.999&&!wantsBlur,borderless=!self.config.topBar,transparentFrame=borderless||tiled;
    BOOL animateWindow=self.window.isVisible&&[self animationsEnabled];
    if(self.config.hyprlandLayout){
        if(!_hyprlandApplied&&_preHyprlandFrame.size.width==0){_preHyprlandFrame=self.window.frame;_preHyprlandVisibleFrame=_lastScreenVisibleFrame;}
        NSScreen *screen=self.window.screen?:NSScreen.mainScreen;
        NSRect visibleFrame=screen?screen.visibleFrame:NSZeroRect;
        if(visibleFrame.size.width>=480&&visibleFrame.size.height>=280){
            NSRect target=TUsableScreenFrame(visibleFrame,self.config.screenInset,screen.backingScaleFactor?:1);
            if(!NSEqualRects(self.window.frame,target))[self.window setFrame:target display:YES animate:animateWindow];
            _lastScreenVisibleFrame=visibleFrame;
        }
        _hyprlandApplied=YES;
    }else if(_hyprlandApplied){if(_preHyprlandFrame.size.width>0){NSScreen *screen=self.window.screen?:NSScreen.mainScreen;NSRect visible=screen?screen.visibleFrame:_preHyprlandVisibleFrame;CGFloat scale=screen?screen.backingScaleFactor:1;NSRect restored=TRemapWindowFrameToScreen(_preHyprlandFrame,_preHyprlandVisibleFrame,visible,self.window.minSize,self.config.screenInset,scale);[self.window setFrame:restored display:YES animate:animateWindow];_lastScreenVisibleFrame=visible;}_hyprlandApplied=NO;_preHyprlandFrame=NSZeroRect;_preHyprlandVisibleFrame=NSZeroRect;}
    NSWindowStyleMask fullscreen=self.window.styleMask&NSWindowStyleMaskFullScreen;self.window.styleMask=fullscreen|NSWindowStyleMaskResizable|(self.config.topBar?(NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable|NSWindowStyleMaskFullSizeContentView):NSWindowStyleMaskBorderless);self.window.titleVisibility=NSWindowTitleHidden;self.window.titlebarAppearsTransparent=YES;self.window.titlebarSeparatorStyle=NSTitlebarSeparatorStyleNone;self.window.movableByWindowBackground=NO;self.window.hasShadow=self.config->windowShadow;self.window.minSize=NSMakeSize(self.config->minimumWindowWidth,self.config->minimumWindowHeight);
    _root.wantsLayer=borderless;_root.layer.backgroundColor=NSColor.clearColor.CGColor;_root.layer.cornerRadius=borderless?self.config->windowCornerRadius:0;_root.layer.masksToBounds=borderless;_root.layer.borderWidth=0;_root.layer.borderColor=nil;
    for(NSUInteger type=NSWindowCloseButton;type<=NSWindowZoomButton;type++)[[self.window standardWindowButton:(NSWindowButton)type] setHidden:borderless];self.window.alphaValue=self.config.windowOpacity;self.window.opaque=transparentFrame?NO:opaque;self.window.backgroundColor=(transparentFrame||!opaque)?NSColor.clearColor:self.config.background;_tabRail.config=self.config;
    if(wantsBlur&&!_effect){_effect=[[NSVisualEffectView alloc]initWithFrame:_root.bounds];_effect.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;_effect.blendingMode=NSVisualEffectBlendingModeBehindWindow;_effect.wantsLayer=YES;[_root addSubview:_effect positioned:NSWindowBelow relativeTo:nil];}else if(!wantsBlur&&_effect){[_effect removeFromSuperview];_effect=nil;}
    _effect.state=wantsBlur?NSVisualEffectStateActive:NSVisualEffectStateInactive;
    if([self.config.blurMaterial isEqual:@"sidebar"])_effect.material=NSVisualEffectMaterialSidebar;else if([self.config.blurMaterial isEqual:@"menu"])_effect.material=NSVisualEffectMaterialMenu;else if([self.config.blurMaterial isEqual:@"popover"])_effect.material=NSVisualEffectMaterialPopover;else if([self.config.blurMaterial isEqual:@"under-window"])_effect.material=NSVisualEffectMaterialUnderWindowBackground;else _effect.material=NSVisualEffectMaterialHUDWindow;
    for(TTerminalView *terminal in _terminals)[terminal setNeedsDisplay:YES];[self rebuildTabs];[self layoutTabs];if(self.terminal)[self focusTerminal:self.terminal];
}
- (void)reloadConfig {[self.config reload];BOOL hiddenPath=[self.config isPluginEnabled:@"hidden-path"];for(TTerminalView *terminal in _terminals){[terminal reloadAppearance];[terminal setHiddenPathEnabled:hiddenPath];}[self applyAppearance];}
- (BOOL)executeExtensionNamed:(NSString *)name query:(NSString *)query {NSString *needle=[name hasPrefix:@"/"]?name:[@"/" stringByAppendingString:name];for(NSDictionary *command in self.extensions.commands){if([command[@"slash"] isEqual:needle]||[command[@"id"] isEqual:name]){NSDictionary *ctx=@{@"query":query?:@"",@"cwd":_cwd?:[self.terminal workingDirectory],@"selection":[self.terminal selectedText]?:@"",@"screen":[self.terminal visibleText]?:@""};[self.extensions executeCommand:command context:ctx terminal:self.terminal];return YES;}}return NO;}
@end
static double TMedianDoubles(double *values,NSUInteger count){if(!count)return 0;for(NSUInteger i=1;i<count;i++){double value=values[i];NSUInteger j=i;while(j&&values[j-1]>value){values[j]=values[j-1];j--;}values[j]=value;}return count&1?values[count/2]:(values[count/2-1]+values[count/2])/2;}
static double TAppFootprintMiB(void){struct rusage_info_v4 usage={0};return proc_pid_rusage(getpid(),RUSAGE_INFO_V4,(rusage_info_t *)&usage)==0?(double)usage.ri_phys_footprint/1048576.0:0;}
static NSData *TBenchmarkPattern(NSString *pattern,NSUInteger bytes){NSData *unit=[pattern dataUsingEncoding:NSUTF8StringEncoding];NSMutableData *data=[NSMutableData dataWithCapacity:bytes];while(data.length+unit.length<=bytes)[data appendData:unit];if(data.length<bytes)[data appendBytes:unit.bytes length:bytes-data.length];return data;}
static double TInAppThroughput(TConfig *config,NSData *data,NSUInteger panes,NSUInteger chunk) {
    double runs[3];
    for(int i=0;i<3;i++)@autoreleasepool{
        TTerminalView *views[4]={nil};
        for(NSUInteger pane=0;pane<panes;pane++)
            views[pane]=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,720,440) config:config];
        CFTimeInterval start=CACurrentMediaTime();
        for(NSUInteger offset=0;offset<data.length;offset+=chunk)@autoreleasepool{
            for(NSUInteger pane=0;pane<panes;pane++)
                [views[pane] consumeBytes:(const uint8_t *)data.bytes+offset length:MIN(chunk,data.length-offset)];
        }
        runs[i]=panes*data.length/1048576.0/MAX(0.000001,CACurrentMediaTime()-start);
    }
    return TMedianDoubles(runs,3);
}

static NSDictionary *TInAppFrameResult(TTerminalView *terminal) {
    NSBitmapImageRep *bitmap=[terminal bitmapImageRepForCachingDisplayInRect:terminal.bounds];
    if(!bitmap)return nil;
    [terminal cacheDisplayInRect:terminal.bounds toBitmapImageRep:bitmap];
    double times[20];
    for(int i=0;i<20;i++)@autoreleasepool{
        CFTimeInterval start=CACurrentMediaTime();
        [terminal cacheDisplayInRect:terminal.bounds toBitmapImageRep:bitmap];
        times[i]=(CACurrentMediaTime()-start)*1000;
    }
    double median=TMedianDoubles(times,20); // Sorts in place.
    return @{@"p50":@(median),@"p95":@(times[18]),@"fps":@(median>0?1000/median:0)};
}

static int TBenchmarkWidth(void) {
    struct winsize size={0};
    return ioctl(STDOUT_FILENO,TIOCGWINSZ,&size)==0&&size.ws_col?size.ws_col:80;
}

static int TRunLocalBenchmark(TConfig *config,NSString *mode) {
    // AppKit needs an application object for offscreen text and image drawing.
    // No live terminal, window, shell or benchmark server is involved.
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
    config.renderer=@"appkit";
    unsetenv("TERMATICA_RENDERER");
    BOOL tty=isatty(STDOUT_FILENO)&&strcmp(getenv("TERM")?:"","dumb");
    BOOL color=tty&&!getenv("NO_COLOR");
    const char *accent=color?"\033[1;36m":"",*reset=color?"\033[0m":"";
    printf("\n%sTermatica %s%s  /  %s\n",accent,TCurrentVersion().UTF8String,reset,TRuntimeArchitecture().UTF8String);
    void (^progress)(int,const char *)=^(int step,const char *name){
        if(!tty)return;
        int cols=TBenchmarkWidth(),width=MIN(28,MAX(4,cols-25)),filled=step*width/7;
        printf("\r\033[2K%s[",accent);
        for(int i=0;i<width;i++)fputs(i<filled?"━":"─",stdout);
        printf("]%s %3d%%",reset,step*100/7);
        if(cols>=30)printf("  %s",name);
        fflush(stdout);
    };
    const char *labels[]={"ASCII","Unicode","Dense styles","ANSI controls","Scroll region"};
    NSArray *patterns=@[@"benchmark plain terminal text 0123456789 abcdefghijklmnopqrstuvwxyz\r\n",
        @"Unicode λ漢字🙂 composed é emoji 👩‍💻\r\n",
        @"\033[38;5;45mA\033[48;5;234mB\033[1mC\033[4mD\033[0m",
        @"\033[38;2;89;194;255mcyan\033[0m \033[1mbold\033[0m \033[4:3munderline\033[0m \033[2Kbenchmark\r\n",
        @"\033[2;20rbenchmark scrolling row 0123456789 abcdefghijklmnopqrstuvwxyz\r\n"];
    BOOL stress=[mode isEqual:@"stress"];
    NSUInteger panes=stress||[mode isEqual:@"multitasking"]?4:1;
    NSUInteger size=stress?4*1048576:1048576;
    NSUInteger chunk=[mode isEqual:@"streaming"]?32:(panes>1?4096:size);
    if(![mode isEqual:@"local"]){
        labels[0]="Markdown";labels[1]="Code review";labels[2]="Diff";labels[3]="Tool log";labels[4]="Progress";
        patterns=@[@"## Next steps\r\n- Run the parser tests and inspect **all** failures.\r\n",
                   @"Review λ → 漢字 👩‍💻  if (offset < length) { parse(input); }\r\n",
                   @"\033[31m- return 0;\033[0m\r\n\033[32m+ return count;\033[0m\r\n",
                   @"\033[1mtest\033[0m {\"command\":\"make check\",\"exit\":0}\r\n",
                   @"\r\033[2KBuilding [======    ] 60%\r\033[2K\033[32mDone\033[0m\r\n"];
        printf("%s / %lu model%s\n%lu bytes per write\n",mode.UTF8String,(unsigned long)panes,panes==1?"":"s",(unsigned long)chunk);
    }
    double rates[5];
    for(int i=0;i<5;i++)@autoreleasepool{
        progress(i,labels[i]);
        rates[i]=TInAppThroughput(config,TBenchmarkPattern(patterns[i],size),panes,chunk);
    }
    progress(5,"Text paint");
    TTerminalView *render=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,720,440) config:config];
    [render consumeData:TBenchmarkPattern(patterns[1],128*1024)];
    [render setNeedsDisplay:YES];
    NSDictionary *textFrame=TInAppFrameResult(render);
    progress(6,"Image paint");
    uint8_t pixels[64*64*4];
    for(int i=0;i<4096;i++){
        pixels[i*4]=(i%64)*4;pixels[i*4+1]=(i/64)*4;pixels[i*4+2]=208;pixels[i*4+3]=255;
    }
    CGColorSpaceRef cs=CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx=CGBitmapContextCreate(pixels,64,64,8,256,cs,(CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGImageRef image=ctx?CGBitmapContextCreateImage(ctx):NULL;
    BOOL imageReady=image!=NULL;
    if(image){[render renderImage:image atRow:1 col:1 width:0 height:0 scale:NO];CGImageRelease(image);}
    if(ctx)CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    [render setNeedsDisplay:YES];
    NSDictionary *imageFrame=imageReady?TInAppFrameResult(render):nil;
    BOOL ok=[imageFrame[@"p50"] doubleValue]>0&&[textFrame[@"p50"] doubleValue]>0;
    progress(7,ok?"Complete":"Incomplete");
    if(tty)puts("");
    int cols=TBenchmarkWidth();
    BOOL wide=cols>=48;
    printf("\n%s%-15s%10s%s\n",accent,"Throughput","MiB/s",reset);
    puts(wide?"-------------------------------------":"-------------------------");
    double peak=1;
    for(int i=0;i<5;i++)peak=MAX(peak,rates[i]);
    for(int i=0;i<5;i++){
        printf("%-15s%10.1f",labels[i],rates[i]);
        if(wide&&tty){
            printf("  %s",accent);
            for(int j=0;j<MAX(1,lround(rates[i]*10/peak));j++)fputs("▰",stdout);
            fputs(reset,stdout);
        }
        puts("");
    }
    printf("\n%s%-10s%9s%9s%s%s\n",accent,"Paint (ms)","Median","P95",wide?"     FPS*":"",reset);
    puts(wide?"----------  -------  -------  -------":"----------  -------  -------");
    for(int i=0;i<2;i++){
        NSDictionary *frame=i?imageFrame:textFrame;
        printf("%-10s",i?"Image":"Text");
        if([frame[@"p50"] doubleValue]<=0){puts("      N/A");continue;}
        printf("%9.3f%9.3f",[frame[@"p50"] doubleValue],[frame[@"p95"] doubleValue]);
        if(wide)printf("%9.1f",[frame[@"fps"] doubleValue]);
        puts("");
    }
    printf("\n3 x %lu MiB  /  20 paints\n",(unsigned long)(panes*size/1048576));
    if(wide)puts("* Offscreen AppKit, excludes display time.");
    else puts("Offscreen AppKit");
    printf("Benchmark process  %.1f MiB\n",TAppFootprintMiB());
    puts("Compare  termatica bench all\n");
    return ok?0:1;
}

static void TApplyMenuShortcut(NSMenuItem *item,NSString *spec) {if(!spec.length){item.keyEquivalent=@"";item.keyEquivalentModifierMask=0;return;}NSArray<NSString *> *parts=[spec.lowercaseString componentsSeparatedByString:@"+"];NSEventModifierFlags mask=0;NSString *key=parts.lastObject;for(NSString *part in parts){if([part isEqual:@"cmd"]||[part isEqual:@"command"])mask|=NSEventModifierFlagCommand;else if([part isEqual:@"shift"])mask|=NSEventModifierFlagShift;else if([part isEqual:@"option"]||[part isEqual:@"alt"])mask|=NSEventModifierFlagOption;else if([part isEqual:@"control"]||[part isEqual:@"ctrl"])mask|=NSEventModifierFlagControl;}NSDictionary<NSString *,NSString *> *special=@{@"space":@" ",@"return":@"\r",@"tab":@"\t",@"delete":@"\x7f",@"left":[NSString stringWithFormat:@"%C",(unichar)NSLeftArrowFunctionKey],@"right":[NSString stringWithFormat:@"%C",(unichar)NSRightArrowFunctionKey],@"up":[NSString stringWithFormat:@"%C",(unichar)NSUpArrowFunctionKey],@"down":[NSString stringWithFormat:@"%C",(unichar)NSDownArrowFunctionKey],@"home":[NSString stringWithFormat:@"%C",(unichar)NSHomeFunctionKey],@"end":[NSString stringWithFormat:@"%C",(unichar)NSEndFunctionKey],@"page-up":[NSString stringWithFormat:@"%C",(unichar)NSPageUpFunctionKey],@"page-down":[NSString stringWithFormat:@"%C",(unichar)NSPageDownFunctionKey],@"forward-delete":[NSString stringWithFormat:@"%C",(unichar)NSDeleteFunctionKey]};if([key isEqual:@"plus"])key=@"+";else if([key hasPrefix:@"f"]&&[[key substringFromIndex:1] integerValue]>=1&&[[key substringFromIndex:1] integerValue]<=12)key=[NSString stringWithFormat:@"%C",(unichar)(NSF1FunctionKey+[[key substringFromIndex:1] integerValue]-1)];else key=special[key]?:key;item.keyEquivalent=key?:@"";item.keyEquivalentModifierMask=mask;}
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
@interface TAppDelegate : NSObject <NSApplicationDelegate,NSUserNotificationCenterDelegate>
@property TConfig *config;
@property TExtensionHost *extensions;
@property NSMutableArray<TWindowController *> *windows;
- (TWindowController *)active;
- (void)newTab:(id)sender;
- (NSDictionary *)rendererFieldReport;
- (NSDictionary *)rendererRetryReport;
- (NSDictionary *)automationReply:(NSDictionary *)request;
- (void)recordFieldEvent:(NSString *)reason;
- (void)reloadAllIfChanged;
- (NSDictionary *)configReloadDiagnostics;
- (TWindowController *)newWindowWithDirectory:(NSString *)directory command:(NSString *)command;
@end

@interface TApplication : NSApplication
@end

@implementation TApplication
- (void)sendEvent:(NSEvent *)event {
    if(event.type==NSEventTypeScrollWheel){NSWindow *target=event.window?:NSApp.keyWindow;TWindowController *controller=[target.windowController isKindOfClass:TWindowController.class]?(TWindowController *)target.windowController:[(TAppDelegate *)self.delegate active];if(controller&&target==controller.window&&[controller routeScrollEvent:event])return;}
    if(event.type==NSEventTypeKeyDown){NSWindow *captureWindow=event.window?:NSApp.keyWindow;TWindowController *captureController=[captureWindow.windowController isKindOfClass:TWindowController.class]?(TWindowController *)captureWindow.windowController:[(TAppDelegate *)self.delegate active];if(captureController&&[captureController captureKeybindingEvent:event])return;TAppDelegate *delegate=(TAppDelegate *)self.delegate;NSDictionary *keys=delegate.config.keybindings;NSArray<NSArray<NSString *> *> *actions=@[@[@"openConfig",@"openConfig:"],@[@"newWindow",@"newWindow:"],@[@"newTab",@"newTab:"],@[@"closeTab",@"closeTab:"],@[@"clearTerminal",@"clearTerminal:"],@[@"searchScrollback",@"searchScrollback:"],@[@"previousPrompt",@"previousPrompt:"],@[@"nextPrompt",@"nextPrompt:"],@[@"reload",@"reloadConfig:"],@[@"copy",@"copy:"],@[@"paste",@"paste:"],@[@"selectAll",@"selectAll:"],@[@"splitHorizontal",@"splitHorizontal:"],@[@"splitVertical",@"splitVertical:"],@[@"nextSplit",@"nextSplit:"],@[@"previousSplit",@"previousSplit:"],@[@"zoomIn",@"zoomIn:"],@[@"zoomOut",@"zoomOut:"],@[@"zoomReset",@"zoomReset:"]];for(NSArray<NSString *> *binding in actions)if(TEventMatchesShortcut(event,keys[binding[0]])){if([binding[0] isEqual:@"newTab"]&&event.isARepeat)return;if([self sendAction:NSSelectorFromString(binding[1]) to:nil from:self])return;}for(NSInteger index=1;index<=9;index++){NSString *name=[NSString stringWithFormat:@"tab%ld",(long)index];if(TEventMatchesShortcut(event,keys[name])){NSMenuItem *sender=[NSMenuItem new];sender.tag=index;if([self sendAction:@selector(selectTab:) to:delegate from:sender])return;}}NSEventModifierFlags mods=event.modifierFlags&NSEventModifierFlagDeviceIndependentFlagsMask;if(!(mods&NSEventModifierFlagCommand)){NSWindow *target=event.window?:NSApp.keyWindow;TWindowController *controller=[target.windowController isKindOfClass:TWindowController.class]?(TWindowController *)target.windowController:[delegate active];if(controller&&target==controller.window){[controller routeKeyEvent:event];return;}}}
    [super sendEvent:event];
}
@end

@implementation TAppDelegate {int _cliSocket;dispatch_source_t _cliSource;NSMutableArray *_configSources;BOOL _configReloadPending;NSString *_lastAppliedConfigFingerprint;NSUInteger _configReloadApplications,_configReloadSkips;NSMutableDictionary<NSString *,NSNumber *> *_fieldEventCounts;NSMutableSet<NSNumber *> *_observedDisplayCounts,*_observedScales,*_observedRefreshRates;NSUInteger _lastDisplayCount,_displayCountChanges,_displayParameterEvents;CFAbsoluteTime _fieldStartedAt;NSString *_fieldSessionIdentifier;}
- (void)recordFieldEvent:(NSString *)reason {
    if(!_fieldStartedAt)_fieldStartedAt=CFAbsoluteTimeGetCurrent();if(!_fieldSessionIdentifier)_fieldSessionIdentifier=NSUUID.UUID.UUIDString.lowercaseString;if(!_fieldEventCounts)_fieldEventCounts=[NSMutableDictionary dictionary];if(!_observedDisplayCounts)_observedDisplayCounts=[NSMutableSet set];if(!_observedScales)_observedScales=[NSMutableSet set];if(!_observedRefreshRates)_observedRefreshRates=[NSMutableSet set];
    NSString *event=reason.length?reason:@"unknown";_fieldEventCounts[event]=@([_fieldEventCounts[event] unsignedIntegerValue]+1);NSUInteger count=NSScreen.screens.count;if(_lastDisplayCount&&count!=_lastDisplayCount)_displayCountChanges++;_lastDisplayCount=count;[_observedDisplayCounts addObject:@(count)];if([event isEqual:NSApplicationDidChangeScreenParametersNotification])_displayParameterEvents++;
    for(NSScreen *screen in NSScreen.screens){CGFloat scale=MAX(1,screen.backingScaleFactor);NSUInteger fps=[screen respondsToSelector:@selector(maximumFramesPerSecond)]?screen.maximumFramesPerSecond:60;[_observedScales addObject:@(scale)];[_observedRefreshRates addObject:@(fps)];}
}
- (void)recoverPresentations:(NSNotification *)notification {
    NSString *reason=notification.name.length?notification.name:@"application-lifecycle";
    if(!NSThread.isMainThread){__weak typeof(self) weakSelf=self;dispatch_async(dispatch_get_main_queue(),^{[weakSelf recordFieldEvent:reason];for(TWindowController *window in weakSelf.windows){if([reason isEqual:NSApplicationDidChangeScreenParametersNotification])[window handleDisplayParametersChanged];else for(TTerminalView *terminal in window.terminals)[terminal recoverPresentationAfterLifecycleChange:reason];}});return;}
    [self recordFieldEvent:reason];
    for(TWindowController *window in self.windows){if([reason isEqual:NSApplicationDidChangeScreenParametersNotification])[window handleDisplayParametersChanged];else for(TTerminalView *terminal in window.terminals)[terminal recoverPresentationAfterLifecycleChange:reason];}
}
- (NSDictionary *)rendererFieldReport {
    if(!_fieldStartedAt)[self recordFieldEvent:@"report-initialization"];
    NSMutableArray *displays=[NSMutableArray array];NSUInteger displayIndex=0;for(NSScreen *screen in NSScreen.screens){CGFloat scale=MAX(1,screen.backingScaleFactor);NSUInteger fps=[screen respondsToSelector:@selector(maximumFramesPerSecond)]?screen.maximumFramesPerSecond:60;[displays addObject:@{@"index":@(displayIndex++),@"main":@(screen==NSScreen.mainScreen),@"pixelWidth":@((NSInteger)llround(screen.frame.size.width*scale)),@"pixelHeight":@((NSInteger)llround(screen.frame.size.height*scale)),@"scale":@(scale),@"maximumFPS":@(fps)}];}
    NSMutableArray *panes=[NSMutableArray array];NSUInteger windowIndex=0,metalPanes=0,appkitPanes=0,quarantinedPanes=0,mismatchPanes=0,totalFailures=0,totalAttempts=0,totalSuccessfulRetries=0,screenTransitionEvents=0,backingScaleEvents=0,observedScreenChanges=0,observedBackingScaleChanges=0;
    for(TWindowController *controller in self.windows){NSUInteger paneIndex=0;for(TTerminalView *terminal in controller.terminals){NSDictionary *state=terminal.diagnosticState,*reasons=[state[@"presentationRecoveryReasons"] isKindOfClass:NSDictionary.class]?state[@"presentationRecoveryReasons"]:@{};NSString *requested=state[@"requestedRenderer"]?:@"appkit",*renderer=state[@"renderer"]?:@"none";BOOL quarantined=[state[@"metalQuarantined"] boolValue];NSUInteger paneDisplay=[NSScreen.screens indexOfObject:terminal.window.screen];screenTransitionEvents+=[reasons[@"window-screen"] unsignedIntegerValue];backingScaleEvents+=[reasons[@"window-backing-scale"] unsignedIntegerValue]+[reasons[@"view-backing-scale"] unsignedIntegerValue];observedScreenChanges+=[state[@"observedScreenChangeCount"] unsignedIntegerValue];observedBackingScaleChanges+=[state[@"observedBackingScaleChangeCount"] unsignedIntegerValue];metalPanes+=[renderer isEqual:@"metal"];appkitPanes+=[renderer isEqual:@"appkit"];quarantinedPanes+=quarantined;mismatchPanes+=![requested isEqual:renderer];totalFailures+=[state[@"metalFailureCount"] unsignedIntegerValue];totalAttempts+=[state[@"metalRetryAttemptCount"] unsignedIntegerValue];totalSuccessfulRetries+=[state[@"metalSuccessfulRetryCount"] unsignedIntegerValue];[panes addObject:@{@"window":@(windowIndex),@"pane":@(paneIndex++),@"displayIndex":@(paneDisplay==NSNotFound?-1:(NSInteger)paneDisplay),@"active":state[@"activeTerminal"]?:@NO,@"firstResponder":state[@"firstResponder"]?:@NO,@"requestedRenderer":requested,@"renderer":renderer,@"rows":state[@"rows"]?:@0,@"columns":state[@"columns"]?:@0,@"renderGeneration":state[@"renderGeneration"]?:@0,@"metalFailed":state[@"metalFailed"]?:@NO,@"metalQuarantined":@(quarantined),@"metalRetryAvailable":state[@"metalRetryAvailable"]?:@NO,@"metalRetryRequiresExplicitAction":state[@"metalRetryRequiresExplicitAction"]?:@NO,@"metalFailureCount":state[@"metalFailureCount"]?:@0,@"metalQuarantineBypassCount":state[@"metalQuarantineBypassCount"]?:@0,@"metalRetryAttemptCount":state[@"metalRetryAttemptCount"]?:@0,@"metalSuccessfulRetryCount":state[@"metalSuccessfulRetryCount"]?:@0,@"lastMetalFailureStage":state[@"lastMetalFailureStage"]?:@"none",@"secondsSinceMetalFailure":state[@"secondsSinceMetalFailure"]?:@(-1),@"secondsSinceMetalRetry":state[@"secondsSinceMetalRetry"]?:@(-1),@"presentationRecoveryCount":state[@"presentationRecoveryCount"]?:@0,@"presentationRecoveryReasons":reasons,@"observedScreenChangeCount":state[@"observedScreenChangeCount"]?:@0,@"observedBackingScaleChangeCount":state[@"observedBackingScaleChangeCount"]?:@0,@"lastPresentationRecovery":state[@"lastPresentationRecovery"]?:@"none"}];}windowIndex++;}
    NSUInteger minimumDisplays=NSUIntegerMax,maximumDisplays=0;for(NSNumber *value in _observedDisplayCounts){minimumDisplays=MIN(minimumDisplays,value.unsignedIntegerValue);maximumDisplays=MAX(maximumDisplays,value.unsignedIntegerValue);}if(minimumDisplays==NSUIntegerMax)minimumDisplays=displays.count;
    NSDictionary *evidence=@{@"evidenceSource":@"observed-runtime-events",@"fieldSessionIdentifier":_fieldSessionIdentifier?:@"unknown-session",@"sessionSeconds":@(MAX(0,CFAbsoluteTimeGetCurrent()-_fieldStartedAt)),@"processArchitecture":TRuntimeArchitecture(),@"translated":@(TProcessIsTranslated()),@"minimumDisplayCount":@(minimumDisplays),@"maximumDisplayCount":@(maximumDisplays),@"observedDisplayCountCount":@(_observedDisplayCounts.count),@"observedScaleCount":@(_observedScales.count),@"observedRefreshRateCount":@(_observedRefreshRates.count),@"displayParameterEvents":@(_displayParameterEvents),@"displayCountChanges":@(_displayCountChanges),@"wakeEvents":@([_fieldEventCounts[NSWorkspaceDidWakeNotification] unsignedIntegerValue]),@"screenWakeEvents":@([_fieldEventCounts[NSWorkspaceScreensDidWakeNotification] unsignedIntegerValue]),@"screenTransitionEvents":@(screenTransitionEvents),@"backingScaleEvents":@(backingScaleEvents),@"observedScreenChanges":@(observedScreenChanges),@"observedBackingScaleChanges":@(observedBackingScaleChanges),@"metalPanes":@(metalPanes),@"quarantinedPanes":@(quarantinedPanes)};NSDictionary *qualification=TFieldQualification(evidence);
    NSString *generated=[NSISO8601DateFormatter stringFromDate:NSDate.date timeZone:NSTimeZone.localTimeZone formatOptions:NSISO8601DateFormatWithInternetDateTime];NSDictionary *info=NSBundle.mainBundle.infoDictionary;return @{@"ok":@YES,@"schemaVersion":@4,@"generatedAt":generated?:@"unknown",@"privacy":@{@"terminalContentIncluded":@NO,@"workingDirectoriesIncluded":@NO,@"configPathIncluded":@NO,@"displayNamesIncluded":@NO},@"rolloutPolicy":@{@"defaultRenderer":@"appkit",@"metalOptIn":@YES,@"appkitAvailable":@YES,@"defaultChangeEligible":qualification[@"defaultChangeEligible"]?:@NO,@"defaultChangeBlocker":@"field-qualification-gates-open"},@"fieldQualification":qualification,@"fieldEvidence":evidence,@"health":@{@"metalPanes":@(metalPanes),@"appkitPanes":@(appkitPanes),@"quarantinedPanes":@(quarantinedPanes),@"rendererMismatchPanes":@(mismatchPanes),@"metalFailureCount":@(totalFailures),@"metalRetryAttemptCount":@(totalAttempts),@"metalSuccessfulRetryCount":@(totalSuccessfulRetries)},@"app":@{@"version":[info[@"CFBundleShortVersionString"] description]?:TCurrentVersion(),@"build":[info[@"CFBundleVersion"] description]?:@"unknown",@"requestedRenderer":self.config.renderer?:@"appkit",@"activeConfig":TActiveConfigName(self.config),@"font":self.config.fontName?:@"unknown",@"fontSize":@(self.config.fontSize),@"windowCount":@(self.windows.count),@"paneCount":@(panes.count)},@"system":@{@"operatingSystem":NSProcessInfo.processInfo.operatingSystemVersionString?:@"unknown",@"processArchitecture":TRuntimeArchitecture(),@"translated":@(TProcessIsTranslated()),@"displayCount":@(displays.count)},@"displays":displays,@"panes":panes};
}
- (NSDictionary *)rendererRetryReport {
    NSMutableArray *results=[NSMutableArray array];NSUInteger requested=0,attempted=0,recovered=0,stillQuarantined=0,unchanged=0,windowIndex=0;
    for(TWindowController *controller in self.windows){NSUInteger paneIndex=0;for(TTerminalView *terminal in controller.terminals){NSDictionary *before=terminal.diagnosticState;if([before[@"requestedRenderer"] isEqual:@"metal"])requested++;NSDictionary *result=[terminal retryMetalRenderer];BOOL didAttempt=[result[@"attempted"] boolValue],didRecover=[result[@"recovered"] boolValue];attempted+=didAttempt;recovered+=didAttempt&&didRecover;stillQuarantined+=didAttempt&&!didRecover;unchanged+=!didAttempt;[results addObject:@{@"window":@(windowIndex),@"pane":@(paneIndex++),@"attempted":@(didAttempt),@"recovered":@(didRecover),@"status":result[@"status"]?:@"unknown",@"before":result[@"before"]?:@"none",@"after":result[@"after"]?:@"none"}];}windowIndex++;}
    return @{@"ok":@(stillQuarantined==0),@"requestedMetalPanes":@(requested),@"attempted":@(attempted),@"recovered":@(recovered),@"stillQuarantined":@(stillQuarantined),@"unchanged":@(unchanged),@"panes":results};
}
- (void)startCLIListener {_cliSocket=socket(AF_UNIX,SOCK_DGRAM,0);if(_cliSocket<0){TLog(@"CLI socket creation failed");return;}NSString *path=TCLISocketPath();if(!TRemoveOwnedSocket(path)){TLog(@"refusing to replace untrusted CLI socket at %@",path);close(_cliSocket);_cliSocket=-1;return;}struct sockaddr_un address={0};address.sun_family=AF_UNIX;strlcpy(address.sun_path,path.fileSystemRepresentation,sizeof(address.sun_path));address.sun_len=(uint8_t)(offsetof(struct sockaddr_un,sun_path)+strlen(address.sun_path)+1);if(bind(_cliSocket,(struct sockaddr *)&address,address.sun_len)<0){TLog(@"CLI socket bind failed: %s",strerror(errno));close(_cliSocket);_cliSocket=-1;return;}chmod(path.fileSystemRepresentation,0600);fcntl(_cliSocket,F_SETFL,O_NONBLOCK);fcntl(_cliSocket,F_SETFD,FD_CLOEXEC);int socketFD=_cliSocket;_cliSource=dispatch_source_create(DISPATCH_SOURCE_TYPE_READ,(uintptr_t)socketFD,0,dispatch_get_main_queue());__weak typeof(self) weakSelf=self;dispatch_source_set_event_handler(_cliSource,^{uint8_t buffer[8192];ssize_t size=0;while((size=recv(socketFD,buffer,sizeof(buffer),0))>0){NSDictionary *request=[NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:buffer length:(NSUInteger)size] options:0 error:nil];if([request isKindOfClass:NSDictionary.class])[weakSelf handleCLIRequest:request];}});dispatch_source_set_cancel_handler(_cliSource,^{close(socketFD);TRemoveOwnedSocket(path);});dispatch_resume(_cliSource);TLog(@"CLI socket listening at %@ with mode 0600",path);}
- (void)checkForUpdatesOnLaunch {
    if(!self.config.updateCheckOnLaunch||!self.config.updateRepository.length)return;NSString *repository=[self.config.updateRepository copy];dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{NSError *error=nil;NSDictionary *release=TLatestRelease(repository,&error);NSString *tag=release[@"tag_name"];if(!tag||TCompareVersions(tag,TCurrentVersion())!=NSOrderedDescending){if(error)TLog(@"launch update check failed: %@",error.localizedDescription);return;}TLog(@"launch update check found %@",tag);dispatch_async(dispatch_get_main_queue(),^{NSUserNotification *notice=[NSUserNotification new];notice.title=[NSString stringWithFormat:@"Termatica %@ is available",tag];notice.informativeText=@"Click Install Now to download, verify, and install it.";notice.soundName=NSUserNotificationDefaultSoundName;notice.hasActionButton=YES;notice.actionButtonTitle=@"Install Now";notice.otherButtonTitle=@"Later";notice.userInfo=@{@"tag":tag,@"repository":repository};NSUserNotificationCenter.defaultUserNotificationCenter.delegate=self;[NSUserNotificationCenter.defaultUserNotificationCenter deliverNotification:notice];NSApp.dockTile.badgeLabel=@"UP";TWindowController *controller=[self active];controller.window.title=[NSString stringWithFormat:@"Termatica · %@ available",tag];});});
}
- (void)userNotificationCenter:(NSUserNotificationCenter *)center didActivateNotification:(NSUserNotification *)notification {if(notification.activationType==NSUserNotificationActivationTypeActionButtonClicked){NSString *cliPath=[NSBundle.mainBundle.executablePath stringByDeletingLastPathComponent];cliPath=[cliPath stringByAppendingPathComponent:@"termatica"];NSTask *task=[[NSTask alloc]init];task.launchPath=cliPath;task.arguments=@[@"update"];[task launch];}}
- (BOOL)userNotificationCenter:(NSUserNotificationCenter *)center shouldPresentNotification:(NSUserNotification *)notification{return YES;}
#pragma clang diagnostic pop
- (void)applicationWillFinishLaunching:(NSNotification *)notification {TLog(@"application delegate started");_cliSocket=-1;if(!_config)_config=[TConfig new];TLog(@"configuration ready");_windows=[NSMutableArray array];[self recordFieldEvent:@"application-launch"];TWindowController *controller=[[TWindowController alloc]initWithConfig:self.config extensions:nil];[self.windows addObject:controller];
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    TWindowController *controller=self.windows.firstObject;
    controller.window.initialFirstResponder=controller.terminal;[controller.window makeFirstResponder:controller.terminal];if([controller animationsEnabled]&&self.config->launchMotion)controller.window.alphaValue*=0.94;[controller showWindow:nil];dispatch_async(dispatch_get_main_queue(),^{[controller animateLaunchReveal];});_extensions=[TExtensionHost new];_extensions.config=_config;controller.extensions=_extensions;_extensions.activeTerminal=controller.terminal;[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(recoverPresentations:) name:NSApplicationDidChangeScreenParametersNotification object:nil];[NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(recoverPresentations:) name:NSWorkspaceDidWakeNotification object:nil];[NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(recoverPresentations:) name:NSWorkspaceScreensDidWakeNotification object:nil];dispatch_after(dispatch_time(DISPATCH_TIME_NOW,100*NSEC_PER_MSEC),dispatch_get_main_queue(),^{TInstallConfiguredPlugins(self.config,NO);[self.config reload];self->_lastAppliedConfigFingerprint=TActiveConfigFingerprint();[self buildMenu];[self startCLIListener];[self.extensions loadExtensions];[self startConfigWatcher];});dispatch_after(dispatch_time(DISPATCH_TIME_NOW,10*NSEC_PER_SEC),dispatch_get_main_queue(),^{[self checkForUpdatesOnLaunch];});}
- (void)startConfigWatcher {for(dispatch_source_t source in _configSources?:@[])dispatch_source_cancel(source);_configSources=[NSMutableArray array];NSMutableOrderedSet<NSString *> *paths=[NSMutableOrderedSet orderedSetWithArray:@[TConfigDirectoryPath(),TConfigProfilesPath(),TConfigSelectionPath(),self.config.path?:TLegacyConfigPath()]];__weak typeof(self) weakSelf=self;for(NSString *path in paths){int fd=open(path.fileSystemRepresentation,O_EVTONLY);if(fd<0){TLog(@"config watcher skipped unavailable path %@",path);continue;}dispatch_source_t source=dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE,fd,DISPATCH_VNODE_WRITE|DISPATCH_VNODE_DELETE|DISPATCH_VNODE_RENAME|DISPATCH_VNODE_EXTEND|DISPATCH_VNODE_ATTRIB|DISPATCH_VNODE_LINK|DISPATCH_VNODE_REVOKE,dispatch_get_global_queue(QOS_CLASS_UTILITY,0));dispatch_source_set_event_handler(source,^{dispatch_async(dispatch_get_main_queue(),^{__strong typeof(weakSelf) self=weakSelf;if(!self||self->_configReloadPending)return;self->_configReloadPending=YES;dispatch_after(dispatch_time(DISPATCH_TIME_NOW,40*NSEC_PER_MSEC),dispatch_get_main_queue(),^{__strong typeof(weakSelf) self=weakSelf;if(!self)return;self->_configReloadPending=NO;[self reloadAllIfChanged];[self startConfigWatcher];});});});dispatch_source_set_cancel_handler(source,^{close(fd);});[_configSources addObject:source];dispatch_resume(source);}TLog(@"config watcher active for %lu paths",(unsigned long)_configSources.count);}
- (void)applicationWillTerminate:(NSNotification *)notification {[NSNotificationCenter.defaultCenter removeObserver:self];[NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];for(dispatch_source_t source in _configSources?:@[])dispatch_source_cancel(source);_configSources=nil;if(_cliSource){dispatch_source_cancel(_cliSource);_cliSource=nil;}else if(_cliSocket>=0){close(_cliSocket);TRemoveOwnedSocket(TCLISocketPath());_cliSocket=-1;}}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender{return YES;}
- (TWindowController *)newWindowWithDirectory:(NSString *)directory command:(NSString *)command {TWindowController *controller=[[TWindowController alloc]initWithConfig:self.config extensions:self.extensions directory:directory command:command];[self.windows addObject:controller];controller.window.initialFirstResponder=controller.terminal;[controller.window makeFirstResponder:controller.terminal];[controller animateLaunchReveal];[controller showWindow:nil];return controller;}
- (void)newWindow:(id)sender {[self newWindowWithDirectory:nil command:nil];}
- (TWindowController *)active {return (TWindowController *)NSApp.keyWindow.windowController?:self.windows.lastObject;}
- (void)newTab:(id)sender {TLog(@"new terminal shortcut");[[self active] addCommandTTerminal];}
- (void)closeTab:(id)sender {TLog(@"close tab shortcut");[[self active] closeTab];}
- (void)selectTab:(NSMenuItem *)sender {[[self active] selectTabNumber:sender.tag];}
- (void)reloadConfig:(id)sender{[self reloadAll];}
- (void)clearTerminal:(id)sender{TLog(@"clear scrollback while preserving prompt");[[self active].terminal clearScrollbackPreservingPrompt];}
- (void)zoomIn:(id)sender{self.config.fontSize=MIN(48,self.config.fontSize+1);for(TTerminalView *terminal in [self active].terminals)[terminal reloadAppearance];}
- (void)zoomOut:(id)sender{self.config.fontSize=MAX(8,self.config.fontSize-1);for(TTerminalView *terminal in [self active].terminals)[terminal reloadAppearance];}
- (void)zoomReset:(id)sender{self.config.fontSize=11;for(TTerminalView *terminal in [self active].terminals)[terminal reloadAppearance];}
- (void)previousPrompt:(id)sender{[[self active].terminal jumpToPromptDirection:-1];}
- (void)searchScrollback:(id)sender{[[self active].terminal searchScrollback];}
- (void)splitHorizontal:(id)sender{[[self active] addSplitWithVerticalDivider:NO];}
- (void)splitVertical:(id)sender{[[self active] addSplitWithVerticalDivider:YES];}
- (void)nextSplit:(id)sender{[[self active] focusAdjacentSplit:1];}
- (void)previousSplit:(id)sender{[[self active] focusAdjacentSplit:-1];}
- (void)nextPrompt:(id)sender{[[self active].terminal jumpToPromptDirection:1];}
- (void)openConfig:(id)sender{[[self active].terminal sendString:@"termatica config\n"];}
- (void)reloadAll {NSDictionary *priorBindings=self.config.keybindings;[self.config ensureEditableFile];[self.config reload];TInstallConfiguredPlugins(self.config,NO);[self.config reload];if(![priorBindings isEqualToDictionary:self.config.keybindings])[self buildMenu];[self.extensions loadExtensions];for(TWindowController *window in self.windows)[window reloadConfig];_lastAppliedConfigFingerprint=TActiveConfigFingerprint();_configReloadApplications++;TLog(@"config reload applied fingerprint=%@ count=%lu",_lastAppliedConfigFingerprint,(unsigned long)_configReloadApplications);}
- (void)reloadAllIfChanged {NSString *fingerprint=TActiveConfigFingerprint();if(_lastAppliedConfigFingerprint&&[_lastAppliedConfigFingerprint isEqual:fingerprint]){_configReloadSkips++;TLog(@"config reload skipped unchanged fingerprint=%@ count=%lu",fingerprint,(unsigned long)_configReloadSkips);return;}[self reloadAll];}
- (NSDictionary *)configReloadDiagnostics {return @{@"applications":@(_configReloadApplications),@"skips":@(_configReloadSkips),@"fingerprint":_lastAppliedConfigFingerprint?:@""};}
- (NSString *)automationDirectory:(id)value {if(![value isKindOfClass:NSString.class]||![value length])return nil;NSString *path=[value stringByExpandingTildeInPath].stringByStandardizingPath;BOOL directory=NO;return [NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&directory]&&directory?path:nil;}
- (NSDictionary *)automationReply:(NSDictionary *)request {
    NSString *action=[request[@"action"] isKindOfClass:NSString.class]?[request[@"action"] lowercaseString]:@"",*text=[request[@"text"] isKindOfClass:NSString.class]?request[@"text"]:nil,*rawDirectory=[request[@"cwd"] isKindOfClass:NSString.class]?request[@"cwd"]:nil,*directory=[self automationDirectory:rawDirectory];if(rawDirectory.length&&!directory)return @{@"ok":@NO,@"error":@"cwd must be an existing directory"};if(text.length>4096)return @{@"ok":@NO,@"error":@"text exceeds the 4096 character limit"};TWindowController *controller=[self active];
    if([action isEqual:@"status"]){NSMutableArray *windows=[NSMutableArray array];for(TWindowController *window in self.windows)[windows addObject:[window automationStatus]];NSUInteger active=[self.windows indexOfObject:controller];return @{@"ok":@YES,@"schemaVersion":@1,@"windows":windows,@"activeWindow":@(active==NSNotFound?0:active+1),@"privacy":@{@"terminalContentIncluded":@NO,@"scrollbackIncluded":@NO,@"commandHistoryIncluded":@NO}};}
    if([action isEqual:@"activate"]){[NSApp activateIgnoringOtherApps:YES];[controller.window makeKeyAndOrderFront:nil];[controller focusTerminal:controller.terminal];return @{@"ok":@YES};}
    if([action isEqual:@"new-window"]){[self newWindowWithDirectory:directory command:text];return @{@"ok":@YES};}
    if(!controller)return @{@"ok":@NO,@"error":@"no terminal window is available"};
    if([action isEqual:@"close"]){NSString *target=[request[@"target"] isKindOfClass:NSString.class]?[request[@"target"] lowercaseString]:@"";if(![@[@"pane",@"tab",@"window"] containsObject:target])return @{@"ok":@NO,@"error":@"close target must be pane, tab, or window"};NSArray<TTerminalView *> *closing=[target isEqual:@"window"]?[controller.terminals copy]:([target isEqual:@"tab"]?[controller terminalsInGroupOfTerminal:controller.terminal]:@[controller.terminal]);NSUInteger total=0;for(TWindowController *window in self.windows)total+=window.terminals.count;if(closing.count>=total)return @{@"ok":@NO,@"error":@"cannot close the final terminal through automation"};for(TTerminalView *terminal in [closing copy])if([controller.terminals containsObject:terminal]){[controller focusTerminal:terminal];[controller closeTab];}if(!controller.terminals.count)[self.windows removeObject:controller];return @{@"ok":@YES,@"closed":target};}
    if([action isEqual:@"new-tab"]){[controller addTabWithDirectory:directory command:text];return @{@"ok":@YES};}
    if([action isEqual:@"split"]){NSString *direction=[request[@"direction"] isKindOfClass:NSString.class]?[request[@"direction"] lowercaseString]:@"horizontal";if(![@[@"horizontal",@"vertical"] containsObject:direction])return @{@"ok":@NO,@"error":@"split direction must be horizontal or vertical"};[controller addSplitWithVerticalDivider:[direction isEqual:@"vertical"] directory:directory command:text];return @{@"ok":@YES};}
    if([action isEqual:@"focus"]){NSString *target=[request[@"target"] isKindOfClass:NSString.class]?[request[@"target"] lowercaseString]:@"";BOOL ok=NO;if([target isEqual:@"next"]||[target isEqual:@"previous"]){[controller focusAdjacentSplit:[target isEqual:@"next"]?1:-1];ok=YES;}else if([target isEqual:@"tab"])ok=[controller focusAutomationTab:[request[@"index"] integerValue]];else if([target isEqual:@"pane"])ok=[controller focusAutomationPane:[request[@"index"] integerValue]];return ok?@{@"ok":@YES}:@{@"ok":@NO,@"error":@"focus target or index is invalid"};}
    if([action isEqual:@"send"]||[action isEqual:@"run"]){if(!text.length)return @{@"ok":@NO,@"error":@"text is required"};[controller.terminal sendString:[action isEqual:@"run"]?[text stringByAppendingString:@"\n"]:text];return @{@"ok":@YES};}
    if([action isEqual:@"key"]){NSDictionary *keys=@{@"enter":@"\r",@"return":@"\r",@"escape":@"\033",@"tab":@"\t",@"up":@"\033[A",@"down":@"\033[B",@"right":@"\033[C",@"left":@"\033[D",@"home":@"\033[H",@"end":@"\033[F",@"page-up":@"\033[5~",@"page-down":@"\033[6~",@"ctrl-c":@"\003",@"ctrl-d":@"\004"};NSString *value=keys[[request[@"key"] lowercaseString]];if(!value)return @{@"ok":@NO,@"error":@"unsupported key"};[controller.terminal sendString:value];return @{@"ok":@YES};}
    if([action isEqual:@"recipe"]){NSArray *commands=[request[@"commands"] isKindOfClass:NSArray.class]?request[@"commands"]:@[];NSString *direction=[request[@"direction"] isEqual:@"vertical"]?@"vertical":@"horizontal";if(!commands.count||commands.count>9)return @{@"ok":@NO,@"error":@"recipe must contain 1 to 9 commands"};for(id command in commands)if(![command isKindOfClass:NSString.class]||[command length]>4096)return @{@"ok":@NO,@"error":@"recipe command is invalid"};[controller.terminal sendString:[commands[0] stringByAppendingString:@"\n"]];for(NSUInteger i=1;i<commands.count;i++)[controller addSplitWithVerticalDivider:[direction isEqual:@"vertical"] directory:nil command:commands[i]];return @{@"ok":@YES,@"panes":@(commands.count)};}
    return @{@"ok":@NO,@"error":@"unknown automation action"};
}
- (void)handleCLIRequest:(NSDictionary *)request {NSString *command=request[@"command"];if([command isEqual:@"automation"])TSendCLIReply(request[@"replyPath"],[self automationReply:request]);else if([command isEqual:@"newTab"])[self automationReply:@{@"action":@"new-tab"}];else if([command isEqual:@"newWindow"])[self automationReply:@{@"action":@"new-window"}];else if([command isEqual:@"splitHorizontal"])[self automationReply:@{@"action":@"split",@"direction":@"horizontal"}];else if([command isEqual:@"splitVertical"])[self automationReply:@{@"action":@"split",@"direction":@"vertical"}];else if([command isEqual:@"sendText"])[self automationReply:@{@"action":@"send",@"text":request[@"text"]?:@""}];else if([command isEqual:@"reload"])[self reloadAll];else if([command isEqual:@"reloadIfChanged"]){[self reloadAllIfChanged];TSendCLIReply(request[@"replyPath"],@{@"ok":@YES,@"config":[self configReloadDiagnostics]});}else if([command isEqual:@"activate"])[self automationReply:@{@"action":@"activate"}];else if([command isEqual:@"run"]&&![[self active] executeExtensionNamed:request[@"name"] query:request[@"query"]])TLog(@"extension command not found: %@",request[@"name"]);else if([command isEqual:@"rendererReport"])TSendCLIReply(request[@"replyPath"],[self rendererFieldReport]);else if([command isEqual:@"rendererRetry"])TSendCLIReply(request[@"replyPath"],[self rendererRetryReport]);else if([command isEqual:@"quit"])[NSApp terminate:nil];}
- (void)buildMenu {
    NSDictionary *keys=self.config.keybindings;NSMenu *main=[NSMenu new];NSApp.mainMenu=main;
    NSMenuItem *appItem=[NSMenuItem new];[main addItem:appItem];NSMenu *app=[NSMenu new];appItem.submenu=app;[app addItemWithTitle:@"About Termatica" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];[app addItem:NSMenuItem.separatorItem];NSMenuItem *config=[app addItemWithTitle:@"Open Configuration…" action:@selector(openConfig:) keyEquivalent:@""];TApplyMenuShortcut(config,keys[@"openConfig"]);[app addItem:NSMenuItem.separatorItem];[app addItemWithTitle:@"Hide Termatica" action:@selector(hide:) keyEquivalent:@"h"];[app addItemWithTitle:@"Quit Termatica" action:@selector(terminate:) keyEquivalent:@"q"];
    NSMenuItem *shellItem=[NSMenuItem new];[main addItem:shellItem];NSMenu *shell=[[NSMenu alloc]initWithTitle:@"Shell"];shellItem.submenu=shell;NSMenuItem *newWindow=[shell addItemWithTitle:@"New Window" action:@selector(newWindow:) keyEquivalent:@""];TApplyMenuShortcut(newWindow,keys[@"newWindow"]);NSMenuItem *newTab=[shell addItemWithTitle:self.config.hyprlandLayout?@"New Tiled Terminal":@"New Tab" action:@selector(newTab:) keyEquivalent:@""];TApplyMenuShortcut(newTab,keys[@"newTab"]);NSMenuItem *closeTab=[shell addItemWithTitle:@"Close Tab" action:@selector(closeTab:) keyEquivalent:@""];TApplyMenuShortcut(closeTab,keys[@"closeTab"]);[shell addItem:NSMenuItem.separatorItem];NSMenuItem *clear=[shell addItemWithTitle:@"Clear Terminal" action:@selector(clearTerminal:) keyEquivalent:@""];TApplyMenuShortcut(clear,keys[@"clearTerminal"]);NSMenuItem *reload=[shell addItemWithTitle:@"Reload Configuration" action:@selector(reloadConfig:) keyEquivalent:@""];TApplyMenuShortcut(reload,keys[@"reload"]);[shell addItem:NSMenuItem.separatorItem];for(NSInteger i=1;i<=9;i++){NSMenuItem *tab=[shell addItemWithTitle:[NSString stringWithFormat:@"Select Tab %ld",(long)i] action:@selector(selectTab:) keyEquivalent:@""];tab.tag=i;tab.target=self;NSString *name=[NSString stringWithFormat:@"tab%ld",(long)i],*fallback=[NSString stringWithFormat:@"cmd+%ld",(long)i];TApplyMenuShortcut(tab,keys[name]?:fallback);}
    NSMenuItem *editItem=[NSMenuItem new];[main addItem:editItem];NSMenu *edit=[[NSMenu alloc]initWithTitle:@"Edit"];editItem.submenu=edit;NSMenuItem *copy=[edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@""];TApplyMenuShortcut(copy,keys[@"copy"]);NSMenuItem *paste=[edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@""];TApplyMenuShortcut(paste,keys[@"paste"]);NSMenuItem *selectAll=[edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@""];TApplyMenuShortcut(selectAll,keys[@"selectAll"]);
    NSMenuItem *viewItem=[NSMenuItem new];[main addItem:viewItem];NSMenu *view=[[NSMenu alloc]initWithTitle:@"View"];viewItem.submenu=view;NSMenuItem *zoomIn=[view addItemWithTitle:@"Increase Text Size" action:@selector(zoomIn:) keyEquivalent:@""];TApplyMenuShortcut(zoomIn,keys[@"zoomIn"]);NSMenuItem *zoomOut=[view addItemWithTitle:@"Decrease Text Size" action:@selector(zoomOut:) keyEquivalent:@""];TApplyMenuShortcut(zoomOut,keys[@"zoomOut"]);NSMenuItem *zoomReset=[view addItemWithTitle:@"Reset Text Size" action:@selector(zoomReset:) keyEquivalent:@""];TApplyMenuShortcut(zoomReset,keys[@"zoomReset"]);[view addItem:NSMenuItem.separatorItem];NSMenuItem *previousPrompt=[view addItemWithTitle:@"Previous Prompt" action:@selector(previousPrompt:) keyEquivalent:@""];TApplyMenuShortcut(previousPrompt,keys[@"previousPrompt"]);NSMenuItem *nextPrompt=[view addItemWithTitle:@"Next Prompt" action:@selector(nextPrompt:) keyEquivalent:@""];TApplyMenuShortcut(nextPrompt,keys[@"nextPrompt"]);NSMenuItem *search=[view addItemWithTitle:@"Search Scrollback" action:@selector(searchScrollback:) keyEquivalent:@""];TApplyMenuShortcut(search,keys[@"searchScrollback"]);NSMenuItem *splitH=[view addItemWithTitle:@"Split Horizontal" action:@selector(splitHorizontal:) keyEquivalent:@""];TApplyMenuShortcut(splitH,keys[@"splitHorizontal"]);NSMenuItem *splitV=[view addItemWithTitle:@"Split Vertical" action:@selector(splitVertical:) keyEquivalent:@""];TApplyMenuShortcut(splitV,keys[@"splitVertical"]);[view addItem:NSMenuItem.separatorItem];NSMenuItem *nextSplit=[view addItemWithTitle:@"Next Split" action:@selector(nextSplit:) keyEquivalent:@""];TApplyMenuShortcut(nextSplit,keys[@"nextSplit"]);NSMenuItem *prevSplit=[view addItemWithTitle:@"Previous Split" action:@selector(previousSplit:) keyEquivalent:@""];TApplyMenuShortcut(prevSplit,keys[@"previousSplit"]);
    for(NSMenuItem *item in main.itemArray)for(NSMenuItem *child in item.submenu.itemArray)if(child.action&&child.target==nil&&child.action!=@selector(copy:)&&child.action!=@selector(paste:)&&child.action!=@selector(selectAll:))child.target=self;
}
@end

@interface TAutomationStatusScriptCommand : NSScriptCommand
@end
@implementation TAutomationStatusScriptCommand
- (id)performDefaultImplementation {NSDictionary *reply=[(TAppDelegate *)NSApp.delegate automationReply:@{@"action":@"status"}];NSData *json=[NSJSONSerialization dataWithJSONObject:reply options:NSJSONWritingSortedKeys error:nil];return [[NSString alloc]initWithData:json encoding:NSUTF8StringEncoding];}
@end
@interface TOneWordAutomationScriptCommand : NSScriptCommand
@end
@implementation TOneWordAutomationScriptCommand
- (id)performDefaultImplementation {TAppDelegate *delegate=(TAppDelegate *)NSApp.delegate;NSString *name=self.commandDescription.commandName.lowercaseString,*direct=[self.directParameter isKindOfClass:NSString.class]?self.directParameter:@"";NSMutableDictionary *request=[NSMutableDictionary dictionary];NSDictionary *actions=@{@"newterminaltab":@"new-tab",@"newterminalwindow":@"new-window",@"splitterminal":@"split",@"splitterminalvertically":@"split",@"sendterminaltext":@"send",@"runterminalcommand":@"run",@"pressterminalkey":@"key"};NSString *action=actions[name];if(action){request[@"action"]=action;if([name isEqual:@"splitterminal"]||[name isEqual:@"splitterminalvertically"])request[@"direction"]=[name hasSuffix:@"vertically"]?@"vertical":@"horizontal";if([action isEqual:@"key"])request[@"key"]=direct;else if(direct.length)request[@"text"]=direct;}else if([name isEqual:@"focusterminal"]){NSArray *raw=[direct componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet];NSMutableArray *parts=[NSMutableArray array];for(NSString *part in raw)if(part.length)[parts addObject:part];request[@"action"]=@"focus";request[@"target"]=parts.count?parts[0]:@"";if(parts.count>1)request[@"index"]=@([parts[1] integerValue]);}else if([name isEqual:@"launchsshrecipe"]){NSString *failure=nil;NSDictionary *recipe=TLaunchRecipeNamed(direct);NSArray *commands=recipe?TLaunchRecipeCommands(recipe,&failure):nil;if(!commands){self.scriptErrorNumber=-1708;self.scriptErrorString=failure?:@"launch recipe not found";return nil;}request[@"action"]=@"recipe";request[@"commands"]=commands;request[@"direction"]=recipe[@"direction"]?:@"horizontal";}NSDictionary *reply=[delegate automationReply:request];if(![reply[@"ok"] boolValue]){self.scriptErrorNumber=-1708;self.scriptErrorString=reply[@"error"]?:@"automation failed";return nil;}return @YES;}
@end
#if TERMATICA_BENCHMARKS
static double TPercentile(double *values,NSUInteger count,double percentile);
static BOOL TWaitForMetalGeneration(TTerminalView *terminal,uint64_t generation,NSTimeInterval seconds);
static int TRunTerminalSelfTest(void) {
    if(TBulkInterval(100,0.2)||TBulkInterval(2,0.02)||
       TBulkInterval(10,0.02)!=1.0/30||TBulkInterval(40,0.02)!=1.0/12)return 250;
    [TApplication sharedApplication];
    @autoreleasepool{
        TConfig *small=[TConfig new];small.renderer=@"appkit";small.scrollback=100;
        TTerminalView *ring=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,650,280) config:small];
        for(int n=0;n<180;n++){
            NSData *row=[[NSString stringWithFormat:@"%03d\033[31mR\033[0m\r\n\033[1mabc\033[0m\r\n",n] dataUsingEncoding:NSUTF8StringEncoding];
            [ring consumeData:row];
        }
        if(ring.renderSnapshot.historyCount!=100)return 241;
        for(int n=0;n<100;n++){
            NSData *hold=nil;
            const TCell *line=[ring lineAtDocumentIndex:n temporary:&hold];
            if(!line||line[4].ch!=' ')return 242;
            if(line[0].ch=='a'){
                if(!(line[0].flags&TBold)||line[2].ch!='c'||line[3].ch!=' ')return 243;
            }else if(line[3].ch!='R'||line[3].fg==line[0].fg)return 244;
        }
        for(int n=0;n<125;n++)
            [ring consumeData:[@"\r\n01234\033[32mé\033[m6789" dataUsingEncoding:NSUTF8StringEncoding]];
        NSData *latinHold=nil;
        const TCell *latin=[ring lineAtDocumentIndex:6 temporary:&latinHold];
        if(!latin||latin[5].ch!=0xe9||latin[5].flags||latin[5].fg==latin[6].fg||
           latin[9].ch!='9'||latin[10].ch!=' ')return 251;
        [ring consumeData:[@"\033[3J" dataUsingEncoding:NSUTF8StringEncoding]];
        if(ring.renderSnapshot.historyCount)return 245;
        [ring consumeData:[@"\033[2J\033[Habc" dataUsingEncoding:NSUTF8StringEncoding]];
        TRenderSnapshot *before=[ring consumeTestFrame:YES];
        [ring consumeData:[@"\rabc" dataUsingEncoding:NSUTF8StringEncoding]];
        TRenderSnapshot *same=[ring consumeTestFrame:NO];
        if(!TLiveDamage(before,same,NULL))return 246;
        [ring consumeData:[@"\raXc" dataUsingEncoding:NSUTF8StringEncoding]];
        TRenderSnapshot *changed=[ring consumeTestFrame:NO];
        NSRange columns;
        if(TLiveDamage(same,changed,NULL)||!TLiveDamage(same,changed,&columns)||
           !NSEqualRanges(columns,NSMakeRange(1,1)))return 247;
        [ring consumeData:[@"\ra\033[1mX\033[mc" dataUsingEncoding:NSUTF8StringEncoding]];
        if(TLiveDamage(changed,[ring consumeTestFrame:NO],&columns))return 248;
        for(int n=0;n<130;n++)
            [ring consumeData:[@"\r\nA\033[32mB\033[mC\033[31mD\033[mE" dataUsingEncoding:NSUTF8StringEncoding]];
        NSData *hold=nil;
        const TCell *dense=[ring lineAtDocumentIndex:2 temporary:&hold];
        if(!dense||dense[4].ch!='E'||dense[0].fg!=dense[4].fg||
           dense[1].fg==dense[3].fg||dense[1].fg==dense[0].fg)return 249;
    }
    CGFloat scrollAccumulator=0;CGFloat scrollUnit=18*0.22;if(TAccumulatePreciseScroll(scrollUnit*0.65,18,YES,&scrollAccumulator)!=0||TAccumulatePreciseScroll(-scrollUnit*0.65,18,NO,&scrollAccumulator)!=0||TAccumulatePreciseScroll(-scrollUnit*0.65,18,NO,&scrollAccumulator)!=-1)return 213;
    if(TRenderShouldPaintCellBackground(0x101216,TDefaultColor,NO,0x101216,0x101216)||!TRenderShouldPaintCellBackground(0x20242C,TDefaultColor,NO,0x20242C,0x101216)||!TRenderShouldPaintCellBackground(TDefaultColor,TDefaultColor,YES,0xD8DEE9,0x101216))return 214;
    NSRect laptopVisible=NSMakeRect(0,23,1440,877),largeExternalVisible=NSMakeRect(-3440,0,3440,1400);NSSize configuredWindow=NSMakeSize(580,350),minimumWindow=NSMakeSize(480,280);NSRect laptopWindow=TInitialWindowFrameForScreen(laptopVisible,configuredWindow,minimumWindow,18,2),fallbackWindow=TRemapWindowFrameToScreen(NSMakeRect(0,0,580,350),NSZeroRect,laptopVisible,minimumWindow,18,2),largeUsable=TUsableScreenFrame(largeExternalVisible,18,1),externalWindow=TRemapWindowFrameToScreen(laptopWindow,laptopVisible,largeExternalVisible,minimumWindow,18,1),hyprlandExternal=TUsableScreenFrame(largeExternalVisible,18,1),returnedWindow=TRemapWindowFrameToScreen(externalWindow,largeExternalVisible,laptopVisible,minimumWindow,18,2);
    if(!NSContainsRect(TUsableScreenFrame(laptopVisible,18,2),laptopWindow)||!NSContainsRect(TUsableScreenFrame(laptopVisible,18,2),fallbackWindow)||NSWidth(laptopWindow)<NSWidth(TUsableScreenFrame(laptopVisible,18,2))*0.83||NSHeight(laptopWindow)<NSHeight(TUsableScreenFrame(laptopVisible,18,2))*0.81)return 204;
    if(!NSContainsRect(largeUsable,externalWindow)||NSWidth(externalWindow)<=NSWidth(laptopWindow)*1.8||NSHeight(externalWindow)<=NSHeight(laptopWindow)*1.3||!NSEqualRects(hyprlandExternal,largeUsable))return 205;
    if(!NSContainsRect(TUsableScreenFrame(laptopVisible,18,2),returnedWindow)||fabs(NSWidth(returnedWindow)-NSWidth(laptopWindow))>1||fabs(NSHeight(returnedWindow)-NSHeight(laptopWindow))>1)return 206;
    TConfig *freshConfig=[TConfig new];freshConfig.oscIntegration=NO;freshConfig.cursorStyle=@"bar";freshConfig->cursorThickness=2;TTerminalView *fresh=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,800,500) config:freshConfig];
    NSEvent *capturedShortcut=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand|NSEventModifierFlagShift timestamp:0 windowNumber:0 context:nil characters:@"T" charactersIgnoringModifiers:@"t" isARepeat:NO keyCode:17];if(![[TShortcutForEvent(capturedShortcut) description] isEqual:@"cmd+shift+t"]||!TEventMatchesShortcut(capturedShortcut,@"shift+command+t"))return 215;[fresh startDiagnosticInputCapture];[fresh consumeData:[@"\033]777;term-keybinding-capture;TESTTOKEN\a" dataUsingEncoding:NSUTF8StringEncoding]];NSString *readyReply=[[NSString alloc]initWithData:[fresh finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding];if(![readyReply isEqual:@"TERMATICABIND:READY:TESTTOKEN\n"]||!fresh.hasPendingKeybindingCapture)return 216;[fresh startDiagnosticInputCapture];if(![fresh captureKeybindingEvent:capturedShortcut])return 217;NSString *captureReply=[[NSString alloc]initWithData:[fresh finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding];if(![captureReply isEqual:@"TERMATICABIND:VALUE:TESTTOKEN:cmd+shift+t\n"]||[fresh captureKeybindingEvent:capturedShortcut]||fresh.hasPendingKeybindingCapture)return 218;NSEvent *commandReturn=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand timestamp:0 windowNumber:0 context:nil characters:@"\r" charactersIgnoringModifiers:@"\r" isARepeat:NO keyCode:36];[fresh startDiagnosticInputCapture];[fresh consumeData:[@"\033]777;term-keybinding-capture;RETURNTEST\a" dataUsingEncoding:NSUTF8StringEncoding]];[fresh finishDiagnosticInputCapture];[fresh startDiagnosticInputCapture];if(![fresh captureKeybindingEvent:commandReturn]||![[[NSString alloc]initWithData:[fresh finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding] isEqual:@"TERMATICABIND:VALUE:RETURNTEST:cmd+return\n"]||!TEventMatchesShortcut(commandReturn,@"cmd+return"))return 219;
    [fresh consumeData:[@"stale-row-a\r\nstale-row-b\r\n" dataUsingEncoding:NSUTF8StringEncoding]];[fresh setValue:@YES forKey:@"freshLaunchAwaitingPrompt"];
    [fresh consumeData:[@"\033]133;A\aCoding/Termatica ; " dataUsingEncoding:NSUTF8StringEncoding]];NSDictionary *freshState=fresh.diagnosticState;
    if([freshState[@"cursorY"] unsignedIntegerValue]!=0||[freshState[@"history"] unsignedIntegerValue]!=0||![[fresh visibleText] isEqual:@"Coding/Termatica ;"])return 50;
    fresh.activeTerminal=YES;TRenderSnapshot *cursorSeed=fresh.renderSnapshot;TRenderSnapshot *cursorBefore=[[TRenderSnapshot alloc]initWithGeneration:cursorSeed.generation metrics:cursorSeed.metrics cells:cursorSeed.cells cellRows:nil underlineStyles:cursorSeed.underlineStyles selectionMask:cursorSeed.selectionMask searchMask:cursorSeed.searchMask linkMask:cursorSeed.linkMask graphemes:cursorSeed.graphemes style:cursorSeed.style links:cursorSeed.links images:cursorSeed.images cursorX:cursorSeed.cursorX cursorY:cursorSeed.cursorY cursorVisible:YES historyCount:cursorSeed.historyCount historyOffset:cursorSeed.historyOffset fullDamage:YES damagedRows:NSMakeRange(0,cursorSeed.metrics.rows)];NSRect cursorBeforeFrame=TCursorRect(cursorBefore);if(fabs(NSWidth(cursorBeforeFrame)-2)>0.01){fprintf(stderr,"terminal-self-test failed stage=cursor-composition-show frame=%s style=%s thickness=%.2f\n",NSStringFromRect(cursorBeforeFrame).UTF8String,[cursorBefore.style[@"cursorStyle"] UTF8String],[cursorBefore.style[@"cursorThickness"] doubleValue]);return 74;}
    [fresh consumeData:[@"\033[D" dataUsingEncoding:NSUTF8StringEncoding]];TRenderSnapshot *cursorAfterSeed=fresh.renderSnapshot;TRenderSnapshot *cursorAfter=[[TRenderSnapshot alloc]initWithGeneration:cursorAfterSeed.generation metrics:cursorAfterSeed.metrics cells:cursorAfterSeed.cells cellRows:nil underlineStyles:cursorAfterSeed.underlineStyles selectionMask:cursorAfterSeed.selectionMask searchMask:cursorAfterSeed.searchMask linkMask:cursorAfterSeed.linkMask graphemes:cursorAfterSeed.graphemes style:cursorAfterSeed.style links:cursorAfterSeed.links images:cursorAfterSeed.images cursorX:cursorAfterSeed.cursorX cursorY:cursorAfterSeed.cursorY cursorVisible:YES historyCount:cursorAfterSeed.historyCount historyOffset:cursorAfterSeed.historyOffset fullDamage:YES damagedRows:NSMakeRange(0,cursorAfterSeed.metrics.rows)];NSRect cursorAfterFrame=TCursorRect(cursorAfter);if(fabs((NSMinX(cursorAfterFrame)-NSMinX(cursorBeforeFrame))+cursorAfter.metrics.cellWidth)>0.01||!NSEqualSizes(cursorBeforeFrame.size,cursorAfterFrame.size))return 75;
    fresh.activeTerminal=NO;
    [fresh consumeData:[@"\r\nsecond-prompt\033]133;A\a" dataUsingEncoding:NSUTF8StringEncoding]];if(![[fresh visibleText] containsString:@"Coding/Termatica ;\nsecond-prompt"])return 51;
    TTerminalView *wrapTerminal=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,800,500) config:freshConfig];NSUInteger wrapColumns=[wrapTerminal.diagnosticState[@"columns"] unsignedIntegerValue];NSMutableString *fullLine=[NSMutableString stringWithCapacity:wrapColumns];for(NSUInteger i=0;i<wrapColumns;i++)[fullLine appendString:@"W"];[fullLine appendString:@"\nX"];[wrapTerminal consumeData:[fullLine dataUsingEncoding:NSUTF8StringEncoding]];TRenderSnapshot *wrapSnapshot=wrapTerminal.renderSnapshot;if([wrapTerminal.diagnosticState[@"cursorY"] unsignedIntegerValue]!=1||wrapSnapshot.cursorX>=wrapSnapshot.metrics.columns)return 61;
    TTerminalView *resizeScroll=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,420,240) config:freshConfig];NSUInteger beforeResizeRows=[resizeScroll.diagnosticState[@"rows"] unsignedIntegerValue],beforeResizeColumns=[resizeScroll.diagnosticState[@"columns"] unsignedIntegerValue];NSMutableString *preResize=[NSMutableString string];for(NSUInteger i=0;i<beforeResizeRows+2;i++)[preResize appendFormat:@"pre-resize-%lu\r\n",(unsigned long)i];[resizeScroll consumeData:[preResize dataUsingEncoding:NSUTF8StringEncoding]];[resizeScroll setFrameSize:NSMakeSize(720,240)];TRenderSnapshot *resized=resizeScroll.renderSnapshot;if(resized.metrics.columns<=beforeResizeColumns)return 92;NSMutableString *alternateResize=[NSMutableString stringWithString:@"\033[?1049h"];for(NSUInteger i=0;i<resized.metrics.rows+2;i++)[alternateResize appendFormat:@"alternate-resize-%lu 漢🙂\r\n",(unsigned long)i];[resizeScroll consumeData:[alternateResize dataUsingEncoding:NSUTF8StringEncoding]];TRenderSnapshot *resizeScrolled=resizeScroll.renderSnapshot;if(!resizeScrolled.isValid||![[resizeScroll visibleText] containsString:@"alternate-resize-"])return 93;
    TTerminalView *regionTerminal=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,800,500) config:freshConfig];
    [regionTerminal consumeData:[@"\033[2J\033[1;1HTOP\033[2;4r\033[2;1HA\033[3;1HB\033[4;1HC\033[4;1H\n" dataUsingEncoding:NSUTF8StringEncoding]];
    TRenderSnapshot *regionSnapshot=regionTerminal.renderSnapshot;const TCell *regionCells=regionSnapshot.cells.bytes;NSUInteger regionColumns=regionSnapshot.metrics.columns;
    if(regionCells[0].ch!='T'||regionCells[regionColumns].ch!='B'||regionCells[2*regionColumns].ch!='C'||regionCells[3*regionColumns].ch!=' ')return 62;
    [regionTerminal consumeData:[@"\033[2;1H\033M" dataUsingEncoding:NSUTF8StringEncoding]];regionSnapshot=regionTerminal.renderSnapshot;regionCells=regionSnapshot.cells.bytes;regionColumns=regionSnapshot.metrics.columns;
    if(regionCells[0].ch!='T'||regionCells[regionColumns].ch!=' '||regionCells[2*regionColumns].ch!='B'||regionCells[3*regionColumns].ch!='C')return 63;
    TConfig *config=[TConfig new];config.scrollback=1000;config.unicodeRendering=YES;config.clipboardRead=@"deny";config.clipboardWrite=@"deny";
    TTerminalView *terminal=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,800,500) config:config];
    NSMutableString *lines=[NSMutableString string];for(NSUInteger i=0;i<240;i++)[lines appendFormat:@"scroll-line-%03lu\r\n",(unsigned long)i];
    [terminal consumeData:[lines dataUsingEncoding:NSUTF8StringEncoding]];TRenderSnapshot *renderSnapshot=[terminal renderSnapshot];if(renderSnapshot.cells.length!=renderSnapshot.metrics.rows*renderSnapshot.metrics.columns*sizeof(TCell)||renderSnapshot.generation==0)return 23;
    NSDictionary *initial=terminal.diagnosticState;if([initial[@"history"] unsignedIntegerValue]<100)return 1;
    [terminal scrollByLines:12];NSInteger offset=[terminal.diagnosticState[@"offset"] integerValue];if(offset!=12)return 2;
    [terminal consumeData:[@"anchored-a\r\nanchored-b\r\n" dataUsingEncoding:NSUTF8StringEncoding]];if([terminal.diagnosticState[@"offset"] integerValue]<=offset)return 3;
    [terminal scrollByLines:-100000];if([terminal.diagnosticState[@"offset"] integerValue]!=0)return 4;
    CGEventRef wheelEvent=CGEventCreateScrollWheelEvent(NULL,kCGScrollEventUnitLine,1,3);CGEventSetFlags(wheelEvent,0);NSEvent *wheel=[NSEvent eventWithCGEvent:wheelEvent];CFRelease(wheelEvent);[terminal routeWheelLines:3 event:wheel modifierFlags:0];
    if([terminal.diagnosticState[@"offset"] integerValue]<=0)return 5;[terminal scrollByLines:-100000];
    TTerminalView *selectionTerminal=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,800,500) config:config];NSMutableString *selectionLines=[NSMutableString string];for(NSUInteger i=0;i<120;i++)[selectionLines appendFormat:@"select-line-%03lu\r\n",(unsigned long)i];[selectionTerminal consumeData:[selectionLines dataUsingEncoding:NSUTF8StringEncoding]];[selectionTerminal scrollByLines:15];TRenderSnapshot *selectionSnapshot=selectionTerminal.renderSnapshot;NSUInteger selectionRow=5;CGFloat selectionLeft=[selectionSnapshot.style[@"left"] doubleValue],selectionTop=[selectionSnapshot.style[@"top"] doubleValue],selectionLocalY=selectionTop+(selectionRow+0.5)*selectionSnapshot.metrics.cellHeight,selectionWindowY=NSHeight(selectionTerminal.bounds)-selectionLocalY;NSEvent *selectionDown=[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:NSMakePoint(selectionLeft+0.5*selectionSnapshot.metrics.cellWidth,selectionWindowY) modifierFlags:0 timestamp:0 windowNumber:0 context:nil eventNumber:10 clickCount:1 pressure:1];NSEvent *selectionDrag=[NSEvent mouseEventWithType:NSEventTypeLeftMouseDragged location:NSMakePoint(selectionLeft+14.5*selectionSnapshot.metrics.cellWidth,selectionWindowY) modifierFlags:0 timestamp:0 windowNumber:0 context:nil eventNumber:11 clickCount:1 pressure:1];NSEvent *selectionUp=[NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:NSMakePoint(selectionLeft+14.5*selectionSnapshot.metrics.cellWidth,selectionWindowY) modifierFlags:0 timestamp:0 windowNumber:0 context:nil eventNumber:12 clickCount:1 pressure:0];[selectionTerminal mouseDown:selectionDown];[selectionTerminal mouseDragged:selectionDrag];[selectionTerminal mouseUp:selectionUp];NSString *anchoredSelection=[selectionTerminal selectedText];selectionSnapshot=selectionTerminal.renderSnapshot;const uint8_t *selectionMask=selectionSnapshot.selectionMask.bytes;if(!anchoredSelection.length||!selectionMask[selectionRow*selectionSnapshot.metrics.columns]){fprintf(stderr,"selection anchor setup failed text='%s' row=%lu selected=%d state=%s\n",anchoredSelection.UTF8String,(unsigned long)selectionRow,selectionMask[selectionRow*selectionSnapshot.metrics.columns],selectionTerminal.diagnosticState.description.UTF8String);return 81;}[selectionTerminal scrollByLines:3];TRenderSnapshot *scrolledSelectionSnapshot=selectionTerminal.renderSnapshot;const uint8_t *scrolledSelectionMask=scrolledSelectionSnapshot.selectionMask.bytes;if(![[selectionTerminal selectedText] isEqual:anchoredSelection]||!scrolledSelectionMask[(selectionRow+3)*scrolledSelectionSnapshot.metrics.columns]||scrolledSelectionMask[selectionRow*scrolledSelectionSnapshot.metrics.columns]){fprintf(stderr,"selection scroll anchor failed before='%s' after='%s' old-row=%d shifted-row=%d\n",anchoredSelection.UTF8String,[selectionTerminal selectedText].UTF8String,scrolledSelectionMask[selectionRow*scrolledSelectionSnapshot.metrics.columns],scrolledSelectionMask[(selectionRow+3)*scrolledSelectionSnapshot.metrics.columns]);return 82;}
    NSUInteger primaryHistory=[terminal.diagnosticState[@"history"] unsignedIntegerValue];
    NSMutableString *alternateLines=[NSMutableString stringWithString:@"PRIMARY-MARKER\033[?1049hALTERNATE-MARKER\r\n"];
    for(NSUInteger i=0;i<120;i++)[alternateLines appendFormat:@"alternate-line-%03lu\r\n",(unsigned long)i];
    [alternateLines appendString:@"\033[?1049l"];
    [terminal consumeData:[alternateLines dataUsingEncoding:NSUTF8StringEncoding]];
    if(![[terminal visibleText] containsString:@"PRIMARY-MARKER"]||[terminal.diagnosticState[@"alternate"] boolValue])return 6;
    if([terminal.diagnosticState[@"history"] unsignedIntegerValue]!=primaryHistory)return 24;
    [terminal consumeData:[@"\r\nREP:A\033[3b" dataUsingEncoding:NSUTF8StringEncoding]];
    if(![[terminal visibleText] containsString:@"REP:AAAA"])return 25;
    [terminal consumeData:[@"\033[?2026h" dataUsingEncoding:NSUTF8StringEncoding]];if(![terminal.diagnosticState[@"synchronizedUpdates"] boolValue])return 26;
    [terminal consumeData:[@"\033[?2026l\033]bsu\a" dataUsingEncoding:NSUTF8StringEncoding]];if(![terminal.diagnosticState[@"synchronizedUpdates"] boolValue])return 27;
    [terminal consumeData:[@"\033]esu\a" dataUsingEncoding:NSUTF8StringEncoding]];if([terminal.diagnosticState[@"synchronizedUpdates"] boolValue])return 28;
    [terminal consumeData:[@"\r\n\033[4:3;38;2;89;194;255mUNICODE:λ漢字🙂 e\u0301\033[0m" dataUsingEncoding:NSUTF8StringEncoding]];
    if(![[terminal visibleText] containsString:@"UNICODE:λ漢字🙂 e\u0301"])return 29;
    NSString *complexUnicode=@"\r\nGRAPHEME:🇦🇺 👩🏽‍💻 하 क्षि";[terminal consumeData:[complexUnicode dataUsingEncoding:NSUTF8StringEncoding]];
    if(![[terminal visibleText] containsString:@"GRAPHEME:🇦🇺 👩🏽‍💻 하 क्षि"])return 49;
    TTerminalView *graphemeLayout=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,800,500) config:config];[graphemeLayout consumeData:[@"A👩🏽‍💻B क्षिC" dataUsingEncoding:NSUTF8StringEncoding]];TRenderSnapshot *graphemeSnapshot=graphemeLayout.renderSnapshot;const TCell *graphemeCells=graphemeSnapshot.cells.bytes;BOOL graphemeColumns=graphemeCells&&graphemeSnapshot.cursorX==7&&graphemeCells[0].ch=='A'&&(graphemeCells[1].flags&(TCluster|TWide))==(TCluster|TWide)&&(graphemeCells[2].flags&TContinuation)&&graphemeCells[3].ch=='B'&&graphemeCells[4].ch==' '&&(graphemeCells[5].flags&TCluster)&&!(graphemeCells[5].flags&TWide)&&graphemeCells[6].ch=='C';if(!graphemeColumns||![[graphemeLayout visibleText] isEqual:@"A👩🏽‍💻B क्षिC"]){fprintf(stderr,"grapheme layout failed text='%s' cursor=%lu\n",graphemeLayout.visibleText.UTF8String,(unsigned long)graphemeSnapshot.cursorX);return 90;}
    TTerminalView *codexRedraw=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,800,500) config:config];[codexRedraw consumeData:[@"\033[2J\033[H\033[?2026hCodex preparing response with wide 漢🙂 tail\033[2;1Hstable-row\033[?2026l" dataUsingEncoding:NSUTF8StringEncoding]];[codexRedraw consumeData:[@"\033[?2026h\033[1;1HOK\033[K\033[2;1H漢\033[2GZ\033[K\033[?2026l" dataUsingEncoding:NSUTF8StringEncoding]];TRenderSnapshot *codexSnapshot=codexRedraw.renderSnapshot;const TCell *codexCells=codexSnapshot.cells.bytes;NSString *codexText=codexRedraw.visibleText;BOOL codexCellsClean=codexCells&&codexSnapshot.metrics.rows>=2&&codexSnapshot.metrics.columns>=2&&codexCells[0].ch=='O'&&codexCells[1].ch=='K'&&codexCells[codexSnapshot.metrics.columns].ch==' '&&codexCells[codexSnapshot.metrics.columns+1].ch=='Z'&&!(codexCells[codexSnapshot.metrics.columns].flags&(TWide|TContinuation))&&!(codexCells[codexSnapshot.metrics.columns+1].flags&(TWide|TContinuation));if(!codexCellsClean||![codexText isEqual:@"OK\n Z"]||[codexRedraw.diagnosticState[@"synchronizedUpdates"] boolValue]){fprintf(stderr,"codex redraw cleanup failed text='%s' cells-clean=%d state=%s\n",codexText.UTF8String,codexCellsClean,codexRedraw.diagnosticState.description.UTF8String);return 89;}
    TTerminalView *wideMetadata=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,800,500) config:config];[wideMetadata consumeData:[@"\033]8;;https://example.com\a\033[4:3m漢\033[0m\033]8;;\a\033[2GZ" dataUsingEncoding:NSUTF8StringEncoding]];TRenderSnapshot *metadataSnapshot=wideMetadata.renderSnapshot;const TCell *metadataCells=metadataSnapshot.cells.bytes;const uint8_t *metadataUnderlines=metadataSnapshot.underlineStyles.bytes,*metadataLinks=metadataSnapshot.linkMask.bytes;BOOL metadataClean=metadataCells&&metadataUnderlines&&metadataLinks&&metadataCells[0].ch==' '&&metadataCells[1].ch=='Z'&&!(metadataCells[0].flags&(TWide|TContinuation))&&!metadataUnderlines[0]&&!metadataLinks[0]&&!metadataLinks[1];if(!metadataClean){fprintf(stderr,"wide metadata cleanup failed text='%s'\n",wideMetadata.visibleText.UTF8String);return 91;}
    TTerminalView *emojiUpgrade=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,800,500) config:config];[emojiUpgrade consumeData:[@"x漢Z\033[H✈️" dataUsingEncoding:NSUTF8StringEncoding]];TRenderSnapshot *emojiSnapshot=emojiUpgrade.renderSnapshot;const TCell *emojiCells=emojiSnapshot.cells.bytes;BOOL emojiPairClean=emojiCells&&(emojiCells[0].flags&(TCluster|TWide))==(TCluster|TWide)&&(emojiCells[1].flags&TContinuation)&&emojiCells[2].ch==' '&&!(emojiCells[2].flags&(TWide|TContinuation))&&emojiCells[3].ch=='Z';if(!emojiPairClean||![[emojiUpgrade visibleText] isEqual:@"✈️ Z"]){fprintf(stderr,"emoji width upgrade cleanup failed text='%s'\n",emojiUpgrade.visibleText.UTF8String);return 103;}
    NSString *tinyPNG=@"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=";[terminal consumeData:[[NSString stringWithFormat:@"\033]1337;File=inline=1:%@\a",tinyPNG] dataUsingEncoding:NSUTF8StringEncoding]];if(!terminal.renderSnapshot.images.count)return 32;
    NSUInteger baselineImages=terminal.renderSnapshot.images.count;[terminal consumeData:[@"\033[?1049h\033_Ga=T,f=32,s=1,v=1,i=101;/wAA/w==\033\\" dataUsingEncoding:NSUTF8StringEncoding]];[terminal waitForImageOperations];if(!terminal.renderSnapshot.images.count)return 66;[terminal consumeData:[@"\033[?1049l" dataUsingEncoding:NSUTF8StringEncoding]];[terminal waitForImageOperations];if(terminal.renderSnapshot.images.count!=baselineImages)return 67;
    [terminal consumeData:[@"\033_Ga=T,f=32,s=1,v=1,i=99,r=2,c=2;/wAA/w==\033\\" dataUsingEncoding:NSUTF8StringEncoding]];[terminal waitForImageOperations];if(terminal.renderSnapshot.images.count<=baselineImages)return 33;
    [terminal consumeData:[@"\033_Ga=d,i=99;\033\\" dataUsingEncoding:NSUTF8StringEncoding]];[terminal waitForImageOperations];if(terminal.renderSnapshot.images.count!=baselineImages)return 34;
    [terminal consumeData:[@"\033_Ga=t,f=32,s=1,v=1,i=100;/wAA/w==\033\\" dataUsingEncoding:NSUTF8StringEncoding]];if(terminal.renderSnapshot.images.count!=baselineImages)return 63;[terminal consumeData:[@"\033_Ga=p,i=100,r=3,c=3;\033\\" dataUsingEncoding:NSUTF8StringEncoding]];[terminal waitForImageOperations];if(terminal.renderSnapshot.images.count<=baselineImages)return 64;[terminal consumeData:[@"\033_Ga=d,i=100;\033\\" dataUsingEncoding:NSUTF8StringEncoding]];[terminal waitForImageOperations];if(terminal.renderSnapshot.images.count!=baselineImages)return 65;
    NSBitmapImageRep *validationBitmap=[terminal bitmapImageRepForCachingDisplayInRect:terminal.bounds];if(!validationBitmap)return 30;[terminal cacheDisplayInRect:terminal.bounds toBitmapImageRep:validationBitmap];
    const uint8_t *validationPixels=validationBitmap.bitmapData;NSUInteger validationBytes=validationBitmap.bytesPerRow*validationBitmap.pixelsHigh;BOOL variedPixels=NO;if(validationPixels&&validationBytes>=4){uint32_t firstPixel=0;memcpy(&firstPixel,validationPixels,sizeof(firstPixel));for(NSUInteger i=4;i+4<=validationBytes;i+=4){uint32_t pixel=0;memcpy(&pixel,validationPixels+i,sizeof(pixel));if(pixel!=firstPixel){variedPixels=YES;break;}}}if(!variedPixels)return 31;
    [terminal consumeData:[@"\033[>1u" dataUsingEncoding:NSUTF8StringEncoding]];
    if(![[terminal functionalKeySequenceForKeyCode:126 modifier:1] isEqual:@"\033[1;1A"])return 7;
    if(![[terminal functionalKeySequenceForKeyCode:125 modifier:2] isEqual:@"\033[1;2B"])return 8;
    NSEvent *up=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:126];
    [terminal startDiagnosticInputCapture];[terminal keyDown:up];
    if(![[[NSString alloc]initWithData:[terminal finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding] isEqual:@"\033[1;1A"])return 9;
    [terminal consumeData:[@"\033[<u\033[?1h" dataUsingEncoding:NSUTF8StringEncoding]];
    if(![[terminal functionalKeySequenceForKeyCode:123 modifier:1] isEqual:@"\033OD"])return 10;
    [terminal consumeData:[@"\033[<u" dataUsingEncoding:NSUTF8StringEncoding]];
    NSArray<NSDictionary *> *optionCases=@[@{@"key":@123,@"characters":@"",@"expected":@"\033b"},@{@"key":@124,@"characters":@"",@"expected":@"\033f"},@{@"key":@51,@"characters":@"\x7f",@"expected":@"\033\x7f"}];
    for(NSDictionary *optionCase in optionCases){NSEvent *optionEvent=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagOption timestamp:0 windowNumber:0 context:nil characters:optionCase[@"characters"] charactersIgnoringModifiers:optionCase[@"characters"] isARepeat:NO keyCode:[optionCase[@"key"] unsignedShortValue]];[terminal startDiagnosticInputCapture];[terminal keyDown:optionEvent];NSString *reported=[[NSString alloc]initWithData:[terminal finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding];if(![reported isEqual:optionCase[@"expected"]])return 57;}
    [terminal consumeData:[@"\033[>7u\033[=8;2u\033[=2;3u" dataUsingEncoding:NSUTF8StringEncoding]];[terminal startDiagnosticInputCapture];[terminal consumeData:[@"\033[?u" dataUsingEncoding:NSUTF8StringEncoding]];if(![[[NSString alloc]initWithData:[terminal finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding] isEqual:@"\033[?13u"])return 68;
    [terminal consumeData:[@"\033[<u\033[=1u\033[?1049h" dataUsingEncoding:NSUTF8StringEncoding]];[terminal startDiagnosticInputCapture];[terminal consumeData:[@"\033[?u" dataUsingEncoding:NSUTF8StringEncoding]];if(![[[NSString alloc]initWithData:[terminal finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding] isEqual:@"\033[?0u"])return 69;
    [terminal consumeData:[@"\033[=2u\033[?1049l" dataUsingEncoding:NSUTF8StringEncoding]];[terminal startDiagnosticInputCapture];[terminal consumeData:[@"\033[?u" dataUsingEncoding:NSUTF8StringEncoding]];if(![[[NSString alloc]initWithData:[terminal finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding] isEqual:@"\033[?1u"])return 70;
    [terminal consumeData:[@"\033[=31u" dataUsingEncoding:NSUTF8StringEncoding]];NSEvent *kittyPress=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagShift timestamp:0 windowNumber:0 context:nil characters:@"A" charactersIgnoringModifiers:@"a" isARepeat:NO keyCode:0];NSEvent *kittyRepeat=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagShift timestamp:0 windowNumber:0 context:nil characters:@"A" charactersIgnoringModifiers:@"a" isARepeat:YES keyCode:0];NSEvent *kittyRelease=[NSEvent keyEventWithType:NSEventTypeKeyUp location:NSZeroPoint modifierFlags:NSEventModifierFlagShift timestamp:0 windowNumber:0 context:nil characters:@"A" charactersIgnoringModifiers:@"a" isARepeat:NO keyCode:0];[terminal startDiagnosticInputCapture];[terminal keyDown:kittyPress];[terminal keyDown:kittyRepeat];[terminal keyUp:kittyRelease];[terminal insertText:@"å" replacementRange:NSMakeRange(NSNotFound,0)];NSString *kittyReport=[[NSString alloc]initWithData:[terminal finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding];if(![kittyReport isEqual:@"\033[97:65;2;65u\033[97:65;2:2;65u\033[97:65;2:3u\033[0;1;229u"])return 71;[terminal consumeData:[@"\033[=0u" dataUsingEncoding:NSUTF8StringEncoding]];
    [terminal consumeData:[@"\033[?1049h" dataUsingEncoding:NSUTF8StringEncoding]];
    [terminal startDiagnosticInputCapture];[terminal routeWheelLines:3 event:wheel modifierFlags:0];
    NSString *alternateScrollReport=[[NSString alloc]initWithData:[terminal finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding];
    if(![alternateScrollReport containsString:@"\033OA"])return 22;
    [terminal consumeData:[@"\033[?1049l" dataUsingEncoding:NSUTF8StringEncoding]];
    NSUInteger inlineHistoryBefore=[terminal.diagnosticState[@"history"] unsignedIntegerValue];
    [terminal consumeData:[@"\033[r\033[2J\033[HINLINE-HISTORY\033[10;1HPINNED-COMPOSER\033[?2004h\033[>7u\033[?1004h\033[?2026h\033[1;8r\033[8;1H\n\033[?2026l\033[r" dataUsingEncoding:NSUTF8StringEncoding]];
    if([terminal.diagnosticState[@"history"] unsignedIntegerValue]!=inlineHistoryBefore+1||[terminal.diagnosticState[@"inlineViewportTop"] unsignedIntegerValue]!=8)return 35;
    [terminal startDiagnosticInputCapture];[terminal routeWheelLines:3 event:wheel modifierFlags:0];
    NSData *codexUpReport=[terminal finishDiagnosticInputCapture];
    NSString *inlineScrolledText=[terminal visibleText];
    if(codexUpReport.length||[terminal.diagnosticState[@"offset"] integerValue]<=0||![inlineScrolledText containsString:@"INLINE-HISTORY"]||![inlineScrolledText containsString:@"PINNED-COMPOSER"])return 36;
    [terminal startDiagnosticInputCapture];[terminal routeWheelLines:-3 event:wheel modifierFlags:0];
    if([terminal finishDiagnosticInputCapture].length||[terminal.diagnosticState[@"offset"] integerValue]!=0)return 37;
    [terminal consumeData:[@"\033[?2004l" dataUsingEncoding:NSUTF8StringEncoding]];[terminal scrollByLines:-100000];[terminal startDiagnosticInputCapture];[terminal routeWheelLines:3 event:wheel modifierFlags:0];
    if([terminal finishDiagnosticInputCapture].length||[terminal.diagnosticState[@"offset"] integerValue]<=0||[terminal.diagnosticState[@"inlineViewport"] boolValue])return 38;
    [terminal scrollByLines:-100000];
    [terminal consumeData:[@"\033[?1000;1006h" dataUsingEncoding:NSUTF8StringEncoding]];
    if(![terminal shouldForwardApplicationMouseWithModifiers:0])return 11;
    if(![terminal shouldForwardApplicationMouseWithModifiers:NSEventModifierFlagOption])return 12;
    if([terminal shouldForwardApplicationMouseWithModifiers:NSEventModifierFlagShift]||[terminal shouldForwardApplicationMouseWithModifiers:NSEventModifierFlagCommand])return 92;
    if(![terminal.diagnosticState[@"mouseEncoding"] isEqual:@"sgr"])return 13;
    [terminal startDiagnosticInputCapture];[terminal routeWheelLines:3 event:wheel modifierFlags:0];
    NSString *wheelReport=[[NSString alloc]initWithData:[terminal finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding];
    if(![wheelReport containsString:@"\033[<64;"]){fprintf(stderr,"mouse wheel report mismatch: %s\n",wheelReport.UTF8String);return 14;}
    [terminal scrollByLines:-100000];[terminal startDiagnosticInputCapture];[terminal routeWheelLines:3 event:wheel modifierFlags:NSEventModifierFlagShift];
    if([terminal finishDiagnosticInputCapture].length||[terminal.diagnosticState[@"offset"] integerValue]<=0)return 15;
    [terminal scrollByLines:-100000];
    NSEventModifierFlags none=0;NSPoint mousePoint=NSMakePoint(160,120),mousePoint2=NSMakePoint(200,145);NSEvent *leftDown=[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:mousePoint modifierFlags:none timestamp:1 windowNumber:0 context:nil eventNumber:20 clickCount:1 pressure:1],*leftUp=[NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:mousePoint modifierFlags:none timestamp:2 windowNumber:0 context:nil eventNumber:21 clickCount:1 pressure:0],*rightDown=[NSEvent mouseEventWithType:NSEventTypeRightMouseDown location:mousePoint modifierFlags:none timestamp:3 windowNumber:0 context:nil eventNumber:22 clickCount:1 pressure:1],*rightUp=[NSEvent mouseEventWithType:NSEventTypeRightMouseUp location:mousePoint modifierFlags:none timestamp:4 windowNumber:0 context:nil eventNumber:23 clickCount:1 pressure:0],*middleDown=[NSEvent mouseEventWithType:NSEventTypeOtherMouseDown location:mousePoint modifierFlags:none timestamp:5 windowNumber:0 context:nil eventNumber:24 clickCount:1 pressure:1],*middleUp=[NSEvent mouseEventWithType:NSEventTypeOtherMouseUp location:mousePoint modifierFlags:none timestamp:6 windowNumber:0 context:nil eventNumber:25 clickCount:1 pressure:0];
    [terminal startDiagnosticInputCapture];[terminal mouseDown:leftDown];[terminal mouseUp:leftUp];[terminal rightMouseDown:rightDown];[terminal rightMouseUp:rightUp];[terminal otherMouseDown:middleDown];[terminal otherMouseUp:middleUp];NSString *buttonReport=[[NSString alloc]initWithData:[terminal finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding];if(![buttonReport containsString:@"\033[<0;"]||![buttonReport containsString:@"m\033[<2;"]||![buttonReport containsString:@"m\033[<1;"]||![buttonReport hasSuffix:@"m"]){fprintf(stderr,"mouse button report mismatch: %s\n",buttonReport.UTF8String);return 83;}
    NSEvent *shiftDown=[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:mousePoint modifierFlags:NSEventModifierFlagShift timestamp:6.5 windowNumber:0 context:nil eventNumber:28 clickCount:1 pressure:1];[terminal startDiagnosticInputCapture];[terminal mouseDown:shiftDown];if([terminal finishDiagnosticInputCapture].length||![terminal.diagnosticState[@"selecting"] boolValue])return 93;[terminal mouseUp:leftUp];
    [terminal consumeData:[@"\033[?1002h" dataUsingEncoding:NSUTF8StringEncoding]];NSEvent *rightDrag=[NSEvent mouseEventWithType:NSEventTypeRightMouseDragged location:mousePoint2 modifierFlags:none timestamp:7 windowNumber:0 context:nil eventNumber:26 clickCount:1 pressure:1];[terminal startDiagnosticInputCapture];[terminal rightMouseDown:rightDown];[terminal rightMouseDragged:rightDrag];[terminal rightMouseDragged:rightDrag];[terminal rightMouseUp:rightUp];NSString *dragReport=[[NSString alloc]initWithData:[terminal finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding];if(![dragReport containsString:@"\033[<2;"]||!([dragReport componentsSeparatedByString:@"\033[<34;"].count==2)||![dragReport hasSuffix:@"m"])return 84;
    [terminal consumeData:[@"\033[?1003h" dataUsingEncoding:NSUTF8StringEncoding]];NSEvent *move=[NSEvent mouseEventWithType:NSEventTypeMouseMoved location:mousePoint2 modifierFlags:none timestamp:8 windowNumber:0 context:nil eventNumber:27 clickCount:0 pressure:0];[terminal startDiagnosticInputCapture];[terminal mouseMoved:move];[terminal mouseMoved:move];NSString *motionReport=[[NSString alloc]initWithData:[terminal finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding];if(![motionReport hasPrefix:@"\033[<35;"]||[motionReport componentsSeparatedByString:@"\033[<"].count!=2)return 85;
    [terminal consumeData:[@"\033[?1003l\033[?1000h\033[?1006l" dataUsingEncoding:NSUTF8StringEncoding]];[terminal startDiagnosticInputCapture];[terminal mouseDown:leftDown];[terminal mouseUp:leftUp];NSData *legacyReport=[terminal finishDiagnosticInputCapture];const uint8_t *legacyBytes=legacyReport.bytes;if(legacyReport.length!=12||legacyBytes[3]!=(uint8_t)32||legacyBytes[9]!=(uint8_t)(32+3))return 86;
    [terminal consumeData:[@"\033[?1000l\033[?9h" dataUsingEncoding:NSUTF8StringEncoding]];[terminal startDiagnosticInputCapture];[terminal mouseDown:leftDown];[terminal mouseUp:leftUp];if([terminal finishDiagnosticInputCapture].length!=6)return 87;[terminal consumeData:[@"\033[?9l" dataUsingEncoding:NSUTF8StringEncoding]];
    [terminal startDiagnosticInputCapture];[terminal consumeData:[@"\033]10;?\a" dataUsingEncoding:NSUTF8StringEncoding]];NSString *colorReply=[[NSString alloc]initWithData:[terminal finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding];if(![colorReply containsString:@"\033]10;rgb:"])return 16;
    [terminal startDiagnosticInputCapture];[terminal consumeData:[@"\033[>c\033[c" dataUsingEncoding:NSUTF8StringEncoding]];NSString *deviceReplies=[[NSString alloc]initWithData:[terminal finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding];if(![deviceReplies isEqual:@"\033[>0;120;0c\033[?1;2c"])return 43;
    [terminal clearTerminal];[terminal consumeData:[@"\033(0lqkx m j\033(B ASCII \033)0\016lqk\017" dataUsingEncoding:NSUTF8StringEncoding]];NSString *graphicsText=[terminal visibleText];if(![graphicsText containsString:@"┌─┐│ └ ┘ ASCII ┌─┐"]||[graphicsText containsString:@"lqk"])return 44;
    TBlockElementRect fullBlock[2],cornerBlock[2];if(TBlockElementRects(0x2588,fullBlock)!=1||fullBlock[0].x!=0||fullBlock[0].y!=0||fullBlock[0].width!=1||fullBlock[0].height!=1||TBlockElementRects(0x2599,cornerBlock)!=2||TBlockElementRects('A',cornerBlock)!=0)return 94;
    TTerminalView *claudeLogo=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,800,500) config:config];[claudeLogo consumeData:[@"▐▛███▜▌\r\n▝▜█████▛▘\r\n  ▘▘ ▝▝" dataUsingEncoding:NSUTF8StringEncoding]];if(![[claudeLogo visibleText] containsString:@"▐▛███▜▌\n▝▜█████▛▘\n  ▘▘ ▝▝"])return 95;
    TTerminalView *clickTerminal=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,800,500) config:config];[clickTerminal consumeData:[@"content" dataUsingEncoding:NSUTF8StringEncoding]];TRenderSnapshot *clickSnapshot=clickTerminal.renderSnapshot;CGFloat clickX=[clickSnapshot.style[@"left"] doubleValue]+clickSnapshot.metrics.cellWidth*2,clickY=[clickSnapshot.style[@"top"] doubleValue]+clickSnapshot.metrics.cellHeight*10.5;NSEvent *blankDown=[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:NSMakePoint(clickX,clickY) modifierFlags:0 timestamp:0 windowNumber:0 context:nil eventNumber:2 clickCount:1 pressure:1];[clickTerminal mouseDown:blankDown];if([clickTerminal.diagnosticState[@"selecting"] boolValue]||[clickTerminal.diagnosticState[@"selection"] boolValue])return 62;
    TConfig *fontConfig=[TConfig new];fontConfig.fontName=@"Monaco";TTabButton *fontButton=[[TTabButton alloc]initWithFrame:NSMakeRect(0,0,32,32)];fontButton.config=fontConfig;[fontButton applyStyleAnimated:NO];if(![fontButton.font.familyName containsString:@"Monaco"])return 63;
    NSEvent *down=[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:NSMakePoint(400,250) modifierFlags:0 timestamp:0 windowNumber:0 context:nil eventNumber:1 clickCount:1 pressure:1];
    NSEvent *mouseUp=[NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:NSMakePoint(400,250) modifierFlags:0 timestamp:0 windowNumber:0 context:nil eventNumber:1 clickCount:1 pressure:0];
    [terminal startDiagnosticInputCapture];[terminal mouseDown:down];[terminal mouseUp:mouseUp];
    if([terminal finishDiagnosticInputCapture].length)return 17;
    if(![terminal.registeredDraggedTypes containsObject:NSPasteboardTypeFileURL])return 39;
    [terminal consumeData:[@"\033[?2004h" dataUsingEncoding:NSUTF8StringEncoding]];
    [terminal startDiagnosticInputCapture];
    if(![terminal insertDroppedFileURLs:@[[NSURL fileURLWithPath:@"/tmp/Termatica drop's.txt"],[NSURL fileURLWithPath:@"/tmp/second file.md"]]])return 40;
    NSString *dropReport=[[NSString alloc]initWithData:[terminal finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding];
    if(![dropReport isEqual:@"\033[200~'/tmp/Termatica drop'\\''s.txt' '/tmp/second file.md'\033[201~"])return 41;
    [terminal consumeData:[@"\033[?2004l" dataUsingEncoding:NSUTF8StringEncoding]];
    [terminal clearTerminal];[terminal consumeData:[@"\033[38:2::1:2:3mX\033[0m" dataUsingEncoding:NSUTF8StringEncoding]];TRenderSnapshot *colonColorSnapshot=terminal.renderSnapshot;const TCell *colonColorCells=colonColorSnapshot.cells.bytes;if(!colonColorCells||((colonColorCells[0].fg&0xFFFFFF)!=0x010203))return 58;
    [terminal consumeData:[@"\033[5 q" dataUsingEncoding:NSUTF8StringEncoding]];if(![terminal.renderSnapshot.style[@"cursorStyle"] isEqual:@"bar"])return 59;[terminal consumeData:[@"\033[3 q" dataUsingEncoding:NSUTF8StringEncoding]];if(![terminal.renderSnapshot.style[@"cursorStyle"] isEqual:@"underline"])return 60;
    [terminal startDiagnosticInputCapture];[terminal consumeData:[@"\033[?2004h\033[?2004$p\033[?9999$p\033[4$p\033[14t\033[18t" dataUsingEncoding:NSUTF8StringEncoding]];NSString *queryReplies=[[NSString alloc]initWithData:[terminal finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding];if(![queryReplies containsString:@"\033[?2004;1$y"]||![queryReplies containsString:@"\033[?9999;0$y"]||![queryReplies containsString:@"\033[4;0$y"]||![queryReplies containsString:@"\033[4;"]||![queryReplies containsString:@"\033[8;"])return 61;[terminal consumeData:[@"\033[?2004l" dataUsingEncoding:NSUTF8StringEncoding]];
    [terminal startDiagnosticInputCapture];[terminal consumeData:[@"\033]4;1;#010203\a\033]4;1;?\a\033]104\a" dataUsingEncoding:NSUTF8StringEncoding]];NSString *paletteReply=[[NSString alloc]initWithData:[terminal finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding];if(![paletteReply containsString:@"\033]4;1;rgb:0101/0202/0303\033\\"]){fprintf(stderr,"OSC 4 reply mismatch: %s\n",paletteReply.UTF8String);return 62;}
    [terminal startDiagnosticInputCapture];[terminal setMarkedText:@"漢" selectedRange:NSMakeRange(1,0) replacementRange:NSMakeRange(NSNotFound,0)];if(!terminal.hasMarkedText)return 63;[terminal insertText:@"漢" replacementRange:NSMakeRange(NSNotFound,0)];NSString *imeReport=[[NSString alloc]initWithData:[terminal finishDiagnosticInputCapture] encoding:NSUTF8StringEncoding];if(terminal.hasMarkedText||![imeReport isEqual:@"漢"])return 64;
    for(NSString *normalRenderer in @[@"appkit",@"metal"]){TConfig *normalTabConfig=[TConfig new];normalTabConfig.renderer=normalRenderer;normalTabConfig.hyprlandLayout=NO;normalTabConfig.tabAnimations=YES;normalTabConfig.shell=@"/usr/bin/true";normalTabConfig.shellArguments=@[];TWindowController *normalTabs=[[TWindowController alloc]initWithConfig:normalTabConfig extensions:nil];[normalTabs.window orderFront:nil];[normalTabs.window makeKeyWindow];for(NSUInteger cycle=0;cycle<4;cycle++){[normalTabs addTab];[normalTabs layoutTabs];NSUInteger visible=0,active=0;NSView *launchSurface=[normalTabs valueForKey:@"tileSurface"];CAShapeLayer *launchSurfaceLayer=[normalTabs valueForKey:@"tileSurfaceLayer"];NSColor *launchColor=[NSColor colorWithCGColor:launchSurfaceLayer.fillColor],*expectedColor=normalTabConfig.background;launchColor=[launchColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace];expectedColor=[expectedColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace];if(launchSurface.hidden||!launchSurfaceLayer.path||!launchColor||!expectedColor||fabs(launchColor.redComponent-expectedColor.redComponent)>0.001||fabs(launchColor.greenComponent-expectedColor.greenComponent)>0.001||fabs(launchColor.blueComponent-expectedColor.blueComponent)>0.001||fabs(launchColor.alphaComponent-expectedColor.alphaComponent)>0.001){for(TTerminalView *cleanup in normalTabs.terminals)[cleanup stopShellTerminating:YES];[normalTabs.window close];return 218;}for(TTerminalView *item in normalTabs.terminals){visible+=!item.hidden;active+=item.activeTerminal;BOOL expectsLayer=[item.diagnosticState[@"renderer"] isEqual:@"metal"];if(item.wantsLayer!=expectsLayer||item.layer.mask||item.layer.animationKeys.count||item.isOpaque||[item.renderSnapshot.style[@"backgroundAlpha"] doubleValue]!=0){for(TTerminalView *cleanup in normalTabs.terminals)[cleanup stopShellTerminating:YES];[normalTabs.window close];return 77;}}if(normalTabs.terminals.count!=cycle+2||visible!=1||active!=1){for(TTerminalView *cleanup in normalTabs.terminals)[cleanup stopShellTerminating:YES];[normalTabs.window close];return 78;}}
        [normalTabs selectTabNumber:1];NSUInteger selectedVisible=0;for(TTerminalView *item in normalTabs.terminals){selectedVisible+=!item.hidden;BOOL expectsLayer=[item.diagnosticState[@"renderer"] isEqual:@"metal"];if(item.wantsLayer!=expectsLayer||item.layer.mask||item.layer.animationKeys.count){for(TTerminalView *cleanup in normalTabs.terminals)[cleanup stopShellTerminating:YES];[normalTabs.window close];return 79;}}if(normalTabs.terminal!=normalTabs.terminals.firstObject||selectedVisible!=1){for(TTerminalView *cleanup in normalTabs.terminals)[cleanup stopShellTerminating:YES];[normalTabs.window close];return 80;}[normalTabs selectTabNumber:2];TTerminalView *selectedBeforeInsert=normalTabs.terminal,*followingBeforeInsert=normalTabs.terminals[2];[normalTabs addTab];TTerminalView *ordinaryTab=normalTabs.terminal;NSUInteger selectedIndex=[normalTabs.terminals indexOfObject:selectedBeforeInsert],ordinaryIndex=[normalTabs.terminals indexOfObject:ordinaryTab],followingIndex=[normalTabs.terminals indexOfObject:followingBeforeInsert];if(ordinaryIndex!=selectedIndex+1||followingIndex!=ordinaryIndex+1||ordinaryTab.splitAnchor){for(TTerminalView *cleanup in normalTabs.terminals)[cleanup stopShellTerminating:YES];[normalTabs.window close];return 197;}NSArray<TTabButton *> *orderedButtons=[normalTabs valueForKey:@"tabButtons"];if(ordinaryIndex>=orderedButtons.count||NSMidY(orderedButtons[selectedIndex].frame)<=NSMidY(orderedButtons[ordinaryIndex].frame)){for(TTerminalView *cleanup in normalTabs.terminals)[cleanup stopShellTerminating:YES];[normalTabs.window close];return 198;}for(TTerminalView *item in normalTabs.terminals)[item stopShellTerminating:YES];[normalTabs.window close];}
    TConfig *shortcutConfig=[TConfig new];shortcutConfig.renderer=@"appkit";shortcutConfig.hyprlandLayout=NO;shortcutConfig.tabAnimations=NO;shortcutConfig.shell=@"/usr/bin/true";shortcutConfig.shellArguments=@[];TWindowController *shortcutSplits=[[TWindowController alloc]initWithConfig:shortcutConfig extensions:nil];[shortcutSplits.window orderFront:nil];[shortcutSplits.window makeKeyWindow];TAppDelegate *shortcutDelegate=[TAppDelegate new];shortcutDelegate.windows=[NSMutableArray arrayWithObject:shortcutSplits];TTerminalView *firstShortcutRoot=shortcutSplits.terminal;[shortcutSplits addTab];TTerminalView *secondShortcutRoot=shortcutSplits.terminal;[shortcutSplits focusTerminal:firstShortcutRoot];[shortcutDelegate newTab:nil];TTerminalView *commandTTab=shortcutSplits.terminal;NSArray<TTerminalView *> *commandTGroup=[shortcutSplits visibleLayoutTerminals];NSUInteger commandTVisible=0;for(TTerminalView *item in shortcutSplits.terminals)commandTVisible+=!item.hidden;NSUInteger firstShortcutIndex=[shortcutSplits.terminals indexOfObject:firstShortcutRoot],commandTIndex=[shortcutSplits.terminals indexOfObject:commandTTab],secondShortcutIndex=[shortcutSplits.terminals indexOfObject:secondShortcutRoot];if(commandTTab.splitAnchor||commandTGroup.count!=1||commandTVisible!=1||!firstShortcutRoot.hidden||!secondShortcutRoot.hidden||firstShortcutIndex+1!=commandTIndex||commandTIndex+1!=secondShortcutIndex)return 200;[shortcutSplits focusTerminal:secondShortcutRoot];[shortcutSplits addSplitWithVerticalDivider:NO];TTerminalView *commandShiftTLower=shortcutSplits.terminal;NSArray<TTerminalView *> *commandShiftTGroup=[shortcutSplits visibleLayoutTerminals];NSUInteger commandShiftTVisible=0;for(TTerminalView *item in shortcutSplits.terminals)commandShiftTVisible+=!item.hidden;if(commandShiftTLower.splitAnchor!=secondShortcutRoot||commandShiftTLower.verticalSplit||commandShiftTGroup.count!=2||commandShiftTVisible!=2||!firstShortcutRoot.hidden||!commandTTab.hidden||fabs(NSWidth(commandShiftTLower.frame)-NSWidth(secondShortcutRoot.frame))>1||!NSIsEmptyRect(NSIntersectionRect(commandShiftTLower.frame,secondShortcutRoot.frame)))return 201;NSRect focusedHalfBefore=secondShortcutRoot.frame,siblingHalfBefore=commandShiftTLower.frame;[shortcutSplits focusTerminal:secondShortcutRoot];[shortcutSplits addSplitWithVerticalDivider:NO];TTerminalView *nestedHorizontal=shortcutSplits.terminal;NSArray<TTerminalView *> *nestedGroup=[shortcutSplits visibleLayoutTerminals];CGFloat nestedGap=shortcutConfig.tileGap,nestedHeight=NSHeight(secondShortcutRoot.frame)+NSHeight(nestedHorizontal.frame)+nestedGap;if(nestedHorizontal.splitAnchor!=secondShortcutRoot||nestedHorizontal.verticalSplit||nestedGroup.count!=3||!NSEqualRects(commandShiftTLower.frame,siblingHalfBefore)||!NSContainsRect(focusedHalfBefore,secondShortcutRoot.frame)||!NSContainsRect(focusedHalfBefore,nestedHorizontal.frame)||fabs(nestedHeight-NSHeight(focusedHalfBefore))>1||fabs(NSWidth(secondShortcutRoot.frame)-NSWidth(focusedHalfBefore))>1||fabs(NSWidth(nestedHorizontal.frame)-NSWidth(focusedHalfBefore))>1||!NSIsEmptyRect(NSIntersectionRect(secondShortcutRoot.frame,nestedHorizontal.frame))||!NSIsEmptyRect(NSIntersectionRect(commandShiftTLower.frame,nestedHorizontal.frame)))return 202;for(TTerminalView *item in shortcutSplits.terminals)[item stopShellTerminating:YES];[shortcutSplits.window close];
    TConfig *hyprCommandConfig=[TConfig new];hyprCommandConfig.renderer=@"appkit";hyprCommandConfig.hyprlandLayout=YES;hyprCommandConfig.tabAnimations=NO;hyprCommandConfig.shell=@"/usr/bin/true";hyprCommandConfig.shellArguments=@[];TWindowController *hyprCommandTabs=[[TWindowController alloc]initWithConfig:hyprCommandConfig extensions:nil];[hyprCommandTabs.window orderFront:nil];[hyprCommandTabs.window makeKeyWindow];TAppDelegate *hyprCommandDelegate=[TAppDelegate new];hyprCommandDelegate.windows=[NSMutableArray arrayWithObject:hyprCommandTabs];TTerminalView *hyprRoot=hyprCommandTabs.terminal;[hyprCommandDelegate newTab:nil];TTerminalView *hyprRight=hyprCommandTabs.terminal;[hyprCommandDelegate newTab:nil];TTerminalView *hyprLowerRight=hyprCommandTabs.terminal;[hyprCommandDelegate newTab:nil];TTerminalView *hyprLowerRightSide=hyprCommandTabs.terminal;[hyprCommandTabs layoutTabs];if(hyprCommandTabs.terminals.count!=4||[hyprCommandTabs visibleLayoutTerminals].count!=4||hyprCommandTabs.terminal!=hyprLowerRightSide||hyprRight.splitAnchor!=hyprRoot||!hyprRight.verticalSplit||hyprLowerRight.splitAnchor!=hyprRight||hyprLowerRight.verticalSplit||hyprLowerRightSide.splitAnchor!=hyprLowerRight||!hyprLowerRightSide.verticalSplit||NSMinX(hyprRight.frame)<=NSMinX(hyprRoot.frame)||NSMinY(hyprRight.frame)<=NSMinY(hyprLowerRight.frame)||NSMinX(hyprLowerRightSide.frame)<=NSMinX(hyprLowerRight.frame))return 211;for(NSUInteger i=0;i<hyprCommandTabs.terminals.count;i++){TTerminalView *item=hyprCommandTabs.terminals[i];if(item.hidden)return 211;for(NSUInteger j=i+1;j<hyprCommandTabs.terminals.count;j++)if(!NSIsEmptyRect(NSIntersectionRect(item.frame,hyprCommandTabs.terminals[j].frame)))return 211;}for(TTerminalView *item in hyprCommandTabs.terminals)[item stopShellTerminating:YES];[hyprCommandTabs.window close];
    TConfig *mixedShortcutConfig=[TConfig new];mixedShortcutConfig.renderer=@"appkit";mixedShortcutConfig.hyprlandLayout=YES;mixedShortcutConfig.tabAnimations=NO;mixedShortcutConfig.shell=@"/usr/bin/true";mixedShortcutConfig.shellArguments=@[];TWindowController *mixedShortcutSplits=[[TWindowController alloc]initWithConfig:mixedShortcutConfig extensions:nil];[mixedShortcutSplits.window orderFront:nil];[mixedShortcutSplits.window makeKeyWindow];TTerminalView *mixedRoot=mixedShortcutSplits.terminal;[mixedShortcutSplits addTab];TTerminalView *mixedRight=mixedShortcutSplits.terminal;NSRect leftHalfBefore=mixedRoot.frame,rightHalfBefore=mixedRight.frame;[mixedShortcutSplits focusTerminal:mixedRoot];[mixedShortcutSplits addSplitWithVerticalDivider:NO];TTerminalView *mixedLowerLeft=mixedShortcutSplits.terminal;NSArray<TTerminalView *> *mixedGroup=[mixedShortcutSplits visibleLayoutTerminals];CGFloat mixedGap=mixedShortcutConfig.tileGap,mixedHeight=NSHeight(mixedRoot.frame)+NSHeight(mixedLowerLeft.frame)+mixedGap;if(mixedRight.splitAnchor||mixedLowerLeft.splitAnchor!=mixedRoot||mixedLowerLeft.verticalSplit||mixedGroup.count!=3||!NSEqualRects(mixedRight.frame,rightHalfBefore)||!NSContainsRect(leftHalfBefore,mixedRoot.frame)||!NSContainsRect(leftHalfBefore,mixedLowerLeft.frame)||fabs(mixedHeight-NSHeight(leftHalfBefore))>1||fabs(NSWidth(mixedRoot.frame)-NSWidth(leftHalfBefore))>1||fabs(NSWidth(mixedLowerLeft.frame)-NSWidth(leftHalfBefore))>1||!NSIsEmptyRect(NSIntersectionRect(mixedRoot.frame,mixedLowerLeft.frame))||!NSIsEmptyRect(NSIntersectionRect(mixedRight.frame,mixedLowerLeft.frame)))return 203;for(TTerminalView *item in mixedShortcutSplits.terminals)[item stopShellTerminating:YES];[mixedShortcutSplits.window close];
    TConfig *splitConfig=[TConfig new];splitConfig.renderer=@"appkit";splitConfig.hyprlandLayout=NO;splitConfig.tabAnimations=NO;splitConfig.shell=@"/usr/bin/true";splitConfig.shellArguments=@[];TWindowController *splits=[[TWindowController alloc]initWithConfig:splitConfig extensions:nil];[splits.window orderFront:nil];[splits.window makeKeyWindow];TTerminalView *splitRoot=splits.terminal;[splits addSplitWithVerticalDivider:NO];TTerminalView *lower=splits.terminal;if(lower.splitAnchor!=splitRoot||lower.verticalSplit||fabs(NSWidth(lower.frame)-NSWidth(splitRoot.frame))>1||!NSIsEmptyRect(NSIntersectionRect(lower.frame,splitRoot.frame)))return 166;NSRect upperPosition=splitRoot.frame,lowerPosition=lower.frame;NSArray<TTerminalView *> *ordinarySplitIdentity=[splits.terminals copy];if(![splits moveLayoutPositionOfTerminal:splitRoot toTerminal:lower])return 209;[splits layoutTabs];if(!NSEqualRects(splitRoot.frame,lowerPosition)||!NSEqualRects(lower.frame,upperPosition)||lower.splitAnchor!=splitRoot||![splits.terminals isEqualToArray:ordinarySplitIdentity])return 209;if(![splits moveLayoutPositionOfTerminal:splitRoot toTerminal:lower])return 210;[splits layoutTabs];if(!NSEqualRects(splitRoot.frame,upperPosition)||!NSEqualRects(lower.frame,lowerPosition))return 210;[splits focusTerminal:splitRoot];[splits addSplitWithVerticalDivider:YES];TTerminalView *right=splits.terminal;NSArray<TTerminalView *> *splitGroup=[splits visibleLayoutTerminals];if(right.splitAnchor!=splitRoot||!right.verticalSplit||splitGroup.count!=3||!NSIsEmptyRect(NSIntersectionRect(right.frame,splitRoot.frame)))return 167;for(NSUInteger i=0;i<splitGroup.count;i++){if(splitGroup[i].hidden||!NSContainsRect(splits.window.contentView.bounds,splitGroup[i].frame))return 168;for(NSUInteger j=i+1;j<splitGroup.count;j++)if(!NSIsEmptyRect(NSIntersectionRect(splitGroup[i].frame,splitGroup[j].frame)))return 169;}[splits revealTabRail];if(![[splits valueForKey:@"tabRailVisible"] boolValue]||![splits valueForKey:@"tabHideTimer"])return 176;[splits hideTabRail];if([[splits valueForKey:@"tabRailVisible"] boolValue])return 177;splitConfig.tabAutoHide=NO;[splits revealTabRail];if(![[splits valueForKey:@"tabRailVisible"] boolValue]||[splits valueForKey:@"tabHideTimer"])return 178;[splits addTab];TTerminalView *ordinary=splits.terminal;NSUInteger ordinaryVisible=0;for(TTerminalView *item in splits.terminals)ordinaryVisible+=!item.hidden;if(ordinary.splitAnchor||ordinaryVisible!=1||[splits usesTiledLayout])return 170;[splits selectTabNumber:1];NSUInteger restoredVisible=0;for(TTerminalView *item in splits.terminals)restoredVisible+=!item.hidden;if(restoredVisible!=3||![splits usesTiledLayout])return 171;[splits.window setContentSize:NSMakeSize(480,280)];for(NSUInteger i=0;i<14;i++)[splits addTab];NSArray<TTabButton *> *railButtons=[splits valueForKey:@"tabButtons"];TTabRailView *rail=[splits valueForKey:@"tabRail"];NSMutableArray<TTabButton *> *shownButtons=[NSMutableArray array];for(TTabButton *button in railButtons)if(!button.hidden)[shownButtons addObject:button];if(!shownButtons.count||shownButtons.count>=railButtons.count||rail.tabCount!=shownButtons.count)return 172;for(NSUInteger i=0;i<shownButtons.count;i++){if(!NSContainsRect(rail.bounds,shownButtons[i].frame))return 173;for(NSUInteger j=i+1;j<shownButtons.count;j++)if(!NSIsEmptyRect(NSIntersectionRect(shownButtons[i].frame,shownButtons[j].frame)))return 174;}TTerminalView *beforeScroll=splits.terminal;if(!rail.scrollTabs)return 179;rail.scrollTabs(-1);if(splits.terminal==beforeScroll)return 179;for(TTerminalView *item in splits.terminals)[item stopShellTerminating:YES];[splits.window close];
    TConfig *tiledConfig=[TConfig new];tiledConfig.renderer=@"appkit";tiledConfig.hyprlandLayout=YES;tiledConfig.tabAnimations=YES;tiledConfig.blur=YES;tiledConfig.hyprlandBlur=YES;tiledConfig.backgroundOpacity=0.37;tiledConfig.background=[NSColor colorWithSRGBRed:0.12 green:0.18 blue:0.26 alpha:tiledConfig.backgroundOpacity];tiledConfig.shell=@"/usr/bin/true";tiledConfig.shellArguments=@[];
    TWindowController *tiles=[[TWindowController alloc]initWithConfig:tiledConfig extensions:nil];[tiles addTab];[tiles.window orderFront:nil];[tiles.window makeKeyWindow];
    if(tiles.terminals.count!=2)return 18;NSUInteger splitCursorCount=0;for(TTerminalView *tile in tiles.terminals)splitCursorCount+=[tile.diagnosticState[@"compositedCursorVisible"] boolValue];if(splitCursorCount!=(tiles.window.isKeyWindow?1:0)||[tiles.terminals.firstObject.diagnosticState[@"compositedCursorVisible"] boolValue])return 216;NSVisualEffectView *stableEffect=[tiles valueForKey:@"effect"];CAShapeLayer *initialEffectMask=(CAShapeLayer *)stableEffect.layer.mask;CAShapeLayer *initialSurfaceLayer=[tiles valueForKey:@"tileSurfaceLayer"];if(!stableEffect||![initialEffectMask isKindOfClass:CAShapeLayer.class]||!CGPathEqualToPath(initialEffectMask.path,initialSurfaceLayer.path)||initialEffectMask.animationKeys.count||initialEffectMask.actions[@"path"]!=NSNull.null||initialEffectMask.actions[@"position"]!=NSNull.null||initialEffectMask.actions[@"bounds"]!=NSNull.null)return 215;for(TTerminalView *tile in tiles.terminals)if(tile.layer.mask||[tile.layer animationForKey:@"termatica.hypr.snap"])return 215;
    for(TTerminalView *tile in tiles.terminals)if([tiles terminalAtRootPoint:NSMakePoint(NSMidX(tile.frame),NSMidY(tile.frame))]!=tile)return 19;
    TTerminalView *leftRoot=tiles.terminals[0],*rightRoot=tiles.terminals[1];[leftRoot consumeData:[@"POSITION-LEFT-CONTENT" dataUsingEncoding:NSUTF8StringEncoding]];[rightRoot consumeData:[@"POSITION-RIGHT-CONTENT" dataUsingEncoding:NSUTF8StringEncoding]];NSRect leftRootBefore=leftRoot.frame,rightRootBefore=rightRoot.frame;NSArray<TTerminalView *> *identityOrder=[tiles.terminals copy];NSEvent *halfDragDown=[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:NSMakePoint(NSMidX(leftRootBefore),NSMidY(leftRootBefore)) modifierFlags:NSEventModifierFlagCommand timestamp:0.1 windowNumber:tiles.window.windowNumber context:nil eventNumber:101 clickCount:1 pressure:1],*halfDragMove=[NSEvent mouseEventWithType:NSEventTypeLeftMouseDragged location:NSMakePoint(NSMidX(rightRootBefore),NSMidY(rightRootBefore)) modifierFlags:NSEventModifierFlagCommand timestamp:0.2 windowNumber:tiles.window.windowNumber context:nil eventNumber:102 clickCount:1 pressure:1],*halfDragUp=[NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:NSMakePoint(NSMidX(rightRootBefore),NSMidY(rightRootBefore)) modifierFlags:NSEventModifierFlagCommand timestamp:0.3 windowNumber:tiles.window.windowNumber context:nil eventNumber:103 clickCount:1 pressure:0];[leftRoot mouseDown:halfDragDown];[leftRoot mouseDragged:halfDragMove];[leftRoot mouseUp:halfDragUp];if(!NSEqualRects(leftRoot.frame,rightRootBefore)||!NSEqualRects(rightRoot.frame,leftRootBefore)||![tiles.terminals isEqualToArray:identityOrder]||leftRoot.splitAnchor||rightRoot.splitAnchor||![[leftRoot visibleText] containsString:@"POSITION-LEFT-CONTENT"]||![[rightRoot visibleText] containsString:@"POSITION-RIGHT-CONTENT"])return 207;if(![tiles moveLayoutPositionOfTerminal:leftRoot toTerminal:rightRoot])return 208;[tiles layoutTabs];if(!NSEqualRects(leftRoot.frame,leftRootBefore)||!NSEqualRects(rightRoot.frame,rightRootBefore))return 208;tiles.terminal=leftRoot;[tiles addSplitWithVerticalDivider:NO];[tiles layoutTabs];TTerminalView *quarter=tiles.terminal;CGFloat quarterHeight=NSHeight(leftRoot.frame)+NSHeight(quarter.frame)+tiledConfig.tileGap;
    if(tiles.terminals.count!=3||!NSEqualRects(rightRoot.frame,rightRootBefore)||!NSContainsRect(leftRootBefore,leftRoot.frame)||!NSContainsRect(leftRootBefore,quarter.frame)||fabs(quarterHeight-NSHeight(leftRootBefore))>1||fabs(NSWidth(quarter.frame)-NSWidth(leftRootBefore))>1||!NSIsEmptyRect(NSIntersectionRect(leftRoot.frame,quarter.frame))||!NSIsEmptyRect(NSIntersectionRect(rightRoot.frame,quarter.frame)))return 52;
    NSView *uniformSurface=[tiles valueForKey:@"tileSurface"];CAShapeLayer *uniformSurfaceLayer=[tiles valueForKey:@"tileSurfaceLayer"];NSColor *surfaceColor=[NSColor colorWithCGColor:uniformSurfaceLayer.fillColor];NSColor *expectedSurface=[tiledConfig.background colorUsingColorSpace:NSColorSpace.sRGBColorSpace],*actualSurface=[surfaceColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace];if(uniformSurface.hidden||!uniformSurfaceLayer.path||!actualSurface||fabs(actualSurface.redComponent-expectedSurface.redComponent)>0.001||fabs(actualSurface.greenComponent-expectedSurface.greenComponent)>0.001||fabs(actualSurface.blueComponent-expectedSurface.blueComponent)>0.001||fabs(actualSurface.alphaComponent-expectedSurface.alphaComponent)>0.001)return 212;CAShapeLayer *splitEffectMask=(CAShapeLayer *)stableEffect.layer.mask;if(!CGPathEqualToPath(splitEffectMask.path,uniformSurfaceLayer.path)||splitEffectMask.animationKeys.count)return 215;uint32_t uniformBackground=TRGB(tiledConfig.background);for(TTerminalView *tile in tiles.terminals){TRenderSnapshot *snapshot=tile.renderSnapshot;if([snapshot.style[@"backgroundAlpha"] doubleValue]!=0||[snapshot.style[@"background"] unsignedIntValue]!=uniformBackground||tile.isOpaque||tile.layer.mask||[tile.layer animationForKey:@"termatica.hypr.snap"])return 212;}
    for(TTerminalView *focusTarget in @[leftRoot,rightRoot,quarter,leftRoot,quarter]){
        [tiles focusTerminal:focusTarget];
        NSUInteger expectedCursorCount=tiles.window.isKeyWindow?1:0,immediateActiveCount=0,immediateCursorCount=0,immediateCompositedCount=0;for(TTerminalView *tile in tiles.terminals){immediateActiveCount+=tile.activeTerminal;immediateCursorCount+=tile.renderSnapshot.cursorVisible;immediateCompositedCount+=[tile.diagnosticState[@"compositedCursorVisible"] boolValue];}
        if(tiles.window.firstResponder!=focusTarget||immediateActiveCount!=1||immediateCursorCount!=expectedCursorCount||immediateCompositedCount!=expectedCursorCount)return 68;
        NSDate *focusDeadline=[NSDate dateWithTimeIntervalSinceNow:0.08];while(focusDeadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
        NSUInteger activeCount=0,visibleCursorCount=0,displayCursorCount=0,compositedCursorCount=0;
        for(TTerminalView *tile in tiles.terminals){if(tile.activeTerminal)activeCount++;if(tile.renderSnapshot.cursorVisible)visibleCursorCount++;if([tile.diagnosticState[@"displayCursorVisible"] boolValue])displayCursorCount++;if([tile.diagnosticState[@"compositedCursorVisible"] boolValue])compositedCursorCount++;}
        if(tiles.terminal!=focusTarget||tiles.window.firstResponder!=focusTarget||activeCount!=1||visibleCursorCount!=expectedCursorCount||displayCursorCount!=expectedCursorCount||compositedCursorCount!=expectedCursorCount)return 68;
    }
    if(TUseIntelCursorOverlay()){NSUInteger intelCursorOverlayUpdates=0,intelCursorOverlays=0;for(TTerminalView *tile in tiles.terminals){intelCursorOverlayUpdates+=[tile.diagnosticState[@"intelCursorOverlayUpdates"] unsignedIntegerValue];intelCursorOverlays+=[tile.diagnosticState[@"intelCursorOverlayVisible"] boolValue];}if(!intelCursorOverlayUpdates||intelCursorOverlays!=(tiles.window.isKeyWindow?1:0))return 219;}
    [tiles focusTerminal:quarter];[quarter consumeData:[@"\033[5 q" dataUsingEncoding:NSUTF8StringEncoding]];[quarter configureBlinkForVisibleWindow:NO];
    if([quarter.diagnosticState[@"blinkRunning"] boolValue])return 217;
    [quarter configureBlinkForVisibleWindow:YES];
    if(![quarter.diagnosticState[@"blinkRunning"] boolValue])return 217;
    NSDate *blinkSettle=[NSDate dateWithTimeIntervalSinceNow:0.10];while(blinkSettle.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];uint64_t generationBeforeBlink=[quarter.diagnosticState[@"renderGeneration"] unsignedLongLongValue];BOOL phaseBeforeBlink=[quarter.diagnosticState[@"cursorBlinkPhase"] boolValue],phaseChanged=NO,frameChanged=NO;NSDate *blinkDeadline=[NSDate dateWithTimeIntervalSinceNow:0.90];while(blinkDeadline.timeIntervalSinceNow>0){[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];NSDictionary *state=quarter.diagnosticState;if([state[@"renderGeneration"] unsignedLongLongValue]>generationBeforeBlink)frameChanged=YES;if([state[@"cursorBlinkPhase"] boolValue]!=phaseBeforeBlink){phaseChanged=YES;break;}}if(!phaseChanged||!frameChanged)return 217;[quarter consumeData:[@"\033[6 q" dataUsingEncoding:NSUTF8StringEncoding]];
    TConfig *otherWindowConfig=[TConfig new];otherWindowConfig.renderer=@"appkit";otherWindowConfig.shell=@"/usr/bin/true";otherWindowConfig.shellArguments=@[];TWindowController *otherWindow=[[TWindowController alloc]initWithConfig:otherWindowConfig extensions:nil];[otherWindow.window orderFront:nil];[otherWindow.window makeKeyWindow];NSDate *keyTransferDeadline=[NSDate dateWithTimeIntervalSinceNow:0.04];while(keyTransferDeadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];NSUInteger oldWindowCursors=0,newWindowCursors=0;for(TTerminalView *tile in tiles.terminals)oldWindowCursors+=tile.renderSnapshot.cursorVisible;for(TTerminalView *tile in otherWindow.terminals)newWindowCursors+=tile.renderSnapshot.cursorVisible;if(oldWindowCursors!=(tiles.window.isKeyWindow?1:0)||newWindowCursors!=(otherWindow.window.isKeyWindow?1:0)||(oldWindowCursors+newWindowCursors)>1)return 69;[otherWindow.terminal stopShellTerminating:YES];[otherWindow.window close];[tiles.window makeKeyWindow];[tiles focusTerminal:quarter];
    tiledConfig.tabAnimations=YES;NSRect quarterSlot=quarter.frame,rootQuarterSlot=leftRoot.frame,halfSlot=rightRoot.frame;NSArray<TTerminalView *> *mixedIdentityOrder=[tiles.terminals copy];TTerminalView *quarterAnchor=quarter.splitAnchor;NSEvent *dragDown=[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:NSMakePoint(NSMidX(quarterSlot),NSMidY(quarterSlot)) modifierFlags:NSEventModifierFlagCommand timestamp:1 windowNumber:tiles.window.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1];NSEvent *dragMove=[NSEvent mouseEventWithType:NSEventTypeLeftMouseDragged location:NSMakePoint(NSMidX(halfSlot),NSMidY(halfSlot)) modifierFlags:NSEventModifierFlagCommand timestamp:2 windowNumber:tiles.window.windowNumber context:nil eventNumber:2 clickCount:1 pressure:1];NSEvent *dragUp=[NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:NSMakePoint(NSMidX(halfSlot),NSMidY(halfSlot)) modifierFlags:NSEventModifierFlagCommand timestamp:3 windowNumber:tiles.window.windowNumber context:nil eventNumber:3 clickCount:1 pressure:0];[quarter mouseDown:dragDown];[quarter mouseDragged:dragMove];[quarter mouseUp:dragUp];
    if(!NSEqualSizes(quarter.frame.size,quarterSlot.size)||!NSEqualSizes(leftRoot.frame.size,rootQuarterSlot.size)||!NSEqualSizes(rightRoot.frame.size,halfSlot.size)||NSMinX(quarter.frame)<=NSMinX(quarterSlot)||NSMinX(leftRoot.frame)<=NSMinX(rootQuarterSlot)||NSMinX(rightRoot.frame)>=NSMinX(halfSlot)||quarter.splitAnchor!=quarterAnchor||rightRoot.splitAnchor||![tiles.terminals isEqualToArray:mixedIdentityOrder])return 53;
    CABasicAnimation *quarterMotion=(CABasicAnimation *)[quarter.layer animationForKey:@"termatica.hypr.snap"],*rightMotion=(CABasicAnimation *)[rightRoot.layer animationForKey:@"termatica.hypr.snap"];BOOL expectsMotion=[tiles animationsEnabled]&&![tiles requiresStableTiledCompositing];if(expectsMotion&&!quarterMotion&&!rightMotion)return 56;if(!expectsMotion&&(quarterMotion||rightMotion))return 56;
    if(expectsMotion)for(CABasicAnimation *motion in @[quarterMotion?:rightMotion,rightMotion?:quarterMotion]){CATransform3D from=[motion.fromValue CATransform3DValue];if(fabs(from.m11-1)>0.0001||fabs(from.m22-1)>0.0001||fabs(from.m33-1)>0.0001)return 175;}
    for(TTerminalView *tile in tiles.terminals){TTerminalView *cursor=tile;NSUInteger depth=0;while(cursor.splitAnchor&&[tiles.terminals containsObject:cursor.splitAnchor]){cursor=cursor.splitAnchor;if(++depth>tiles.terminals.count)return 54;}}
    for(TTerminalView *tile in tiles.terminals)if([tiles terminalAtRootPoint:NSMakePoint(NSMidX(tile.frame),NSMidY(tile.frame))]!=tile)return 55;
    for(TTerminalView *tile in tiles.terminals)[tile stopShellTerminating:YES];[tiles.window close];
    TConfig *denseConfig=[TConfig new];denseConfig.renderer=@"appkit";denseConfig.hyprlandLayout=YES;denseConfig.tabAnimations=YES;denseConfig.blur=NO;denseConfig.shell=@"/usr/bin/true";denseConfig.shellArguments=@[];TWindowController *dense=[[TWindowController alloc]initWithConfig:denseConfig extensions:nil];[dense.window orderFront:nil];[dense.window setContentSize:NSMakeSize(1200,800)];TTerminalView *denseRoot=dense.terminal;[denseRoot consumeData:[@"DENSE-ROOT-CONTENT" dataUsingEncoding:NSUTF8StringEncoding]];for(NSUInteger index=1;index<16;index++){[dense addTab];[dense.terminal consumeData:[[NSString stringWithFormat:@"DENSE-%02lu-CONTENT",(unsigned long)index] dataUsingEncoding:NSUTF8StringEncoding]];}[dense layoutTabs];if(dense.terminals.count!=16)return 96;CGFloat denseRootArea=NSWidth(denseRoot.frame)*NSHeight(denseRoot.frame),denseMinimumWidth=CGFLOAT_MAX,denseMinimumHeight=CGFLOAT_MAX;for(NSUInteger i=0;i<dense.terminals.count;i++){TTerminalView *item=dense.terminals[i];denseMinimumWidth=MIN(denseMinimumWidth,NSWidth(item.frame));denseMinimumHeight=MIN(denseMinimumHeight,NSHeight(item.frame));if(item.hidden||!NSContainsRect(dense.window.contentView.bounds,item.frame)||!item.renderSnapshot.isValid){fprintf(stderr,"hyprland dense invalid index=%lu hidden=%d frame=%s bounds=%s snapshot=%s\n",(unsigned long)i,item.hidden,NSStringFromRect(item.frame).UTF8String,NSStringFromRect(dense.window.contentView.bounds).UTF8String,item.diagnosticState.description.UTF8String);return 97;}for(NSUInteger j=i+1;j<dense.terminals.count;j++)if(!NSIsEmptyRect(NSIntersectionRect(item.frame,dense.terminals[j].frame)))return 98;}if(denseMinimumWidth<250||denseMinimumHeight<160){fprintf(stderr,"hyprland dense undersized minimum=%.1fx%.1f\n",denseMinimumWidth,denseMinimumHeight);return 99;}while(dense.terminals.count>4){[dense focusTerminal:dense.terminals.lastObject];[dense closeTab];}[dense layoutTabs];CGFloat expandedArea=NSWidth(denseRoot.frame)*NSHeight(denseRoot.frame);if(dense.terminals.count!=4||expandedArea<denseRootArea*3||![[denseRoot visibleText] containsString:@"DENSE-ROOT-CONTENT"]||denseRoot.renderSnapshot.metrics.viewportWidth!=NSWidth(denseRoot.frame)||denseRoot.renderSnapshot.metrics.viewportHeight!=NSHeight(denseRoot.frame)){fprintf(stderr,"hyprland close-expand invalid count=%lu before=%.1f after=%.1f frame=%s snapshot=%s text=%s\n",(unsigned long)dense.terminals.count,denseRootArea,expandedArea,NSStringFromRect(denseRoot.frame).UTF8String,denseRoot.diagnosticState.description.UTF8String,denseRoot.visibleText.UTF8String);return 100;}for(NSUInteger i=0;i<dense.terminals.count;i++){TTerminalView *item=dense.terminals[i];if(item.hidden||NSWidth(item.frame)<500||NSHeight(item.frame)<350||!NSContainsRect(dense.window.contentView.bounds,item.frame))return 101;for(NSUInteger j=i+1;j<dense.terminals.count;j++)if(!NSIsEmptyRect(NSIntersectionRect(item.frame,dense.terminals[j].frame)))return 102;}for(TTerminalView *item in dense.terminals)[item stopShellTerminating:YES];[dense.window close];
    fprintf(stdout,"terminal-self-test ok history=%lu rows=%lu columns=%lu keyboard=kitty+legacy mouse=default-tui-clicks+shift-selection+buttons+drag+motion+tui-wheel selection=document-anchored wheel=normal+hyprland+direction-stable codex-redraw=wide-cell-clean+metadata-clean+emoji-upgrade-pair-clean+cell-clipped+cursor-frame-atomic+intel-overlay-isolated claude-logo=seamless-block-geometry graphemes=column-stable resize=alternate-scroll-safe+monitor-adaptive tabs=surface-stable+selected-below+command-t-hyprland-dwindle+inactive-cursor-cleared layout=command-t-vertical-horizontal-alternation+nested-half-preserves-sibling+hyprland-pane-local+independent-mixed-splits+balanced-16-pane-close-expand+position-move-preserves-tile-identity+shape+content tint=window-owned-all-layouts+launch-stable+tabs-stable+splits-stable+windows-stable+focus-stable+renderer-independent+default-bg-idempotent motion=opaque-translation-only+translucent-static rail=top-to-bottom+bounded\n",(unsigned long)[initial[@"history"] unsignedIntegerValue],(unsigned long)[initial[@"rows"] unsignedIntegerValue],(unsigned long)[initial[@"columns"] unsignedIntegerValue]);
    return 0;
}

static int TRunRendererReliabilitySelfTest(void) {
    [TApplication sharedApplication];
    NSArray<NSString *> *requestedRenderers=getenv("CI")?@[@"appkit"]:@[@"appkit",@"metal"];
    NSUInteger focusSwitches=0,lifecycleRecoveries=0,metalRuns=0;
    for(NSString *requested in requestedRenderers){
        TConfig *config=[TConfig new];config.renderer=requested;config.blur=NO;config.hyprlandLayout=YES;config.tabAnimations=NO;config.shell=@"/usr/bin/true";config.shellArguments=@[];
        TWindowController *controller=[[TWindowController alloc]initWithConfig:config extensions:nil];[controller addTab];[controller addTab];[controller.window orderFront:nil];[controller.window makeKeyWindow];for(TTerminalView *terminal in controller.terminals)[terminal preparePresentation];[controller layoutTabs];for(TTerminalView *terminal in controller.terminals)[terminal recoverPresentationAfterLifecycleChange];NSDate *readyDeadline=[NSDate dateWithTimeIntervalSinceNow:0.08];while(readyDeadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
        if(controller.terminals.count!=3){[controller.window close];fprintf(stderr,"renderer-reliability-self-test failed stage=terminals requested=%s\n",requested.UTF8String);return 110;}
        BOOL metalActive=[controller.terminals.firstObject.diagnosticState[@"renderer"] isEqual:@"metal"];if([requested isEqual:@"metal"]&&metalActive)metalRuns++;
        for(NSUInteger index=0;index<controller.terminals.count;index++)[controller.terminals[index] consumeData:[[NSString stringWithFormat:@"PHASE5-PANE-%lu λ漢🙂",(unsigned long)index] dataUsingEncoding:NSUTF8StringEncoding]];
        for(NSUInteger cycle=0;cycle<120;cycle++){
            TTerminalView *target=controller.terminals[cycle%controller.terminals.count];[controller focusTerminal:target];focusSwitches++;
            if(cycle%12==0){NSSize size=NSMakeSize(880+(cycle%5)*11,600+(cycle%7)*9);[controller.window setContentSize:size];for(TTerminalView *terminal in controller.terminals)[terminal recoverPresentationAfterLifecycleChange];lifecycleRecoveries+=controller.terminals.count;}
            if(cycle==40||cycle==80){config.fontName=cycle==40?@"Monaco":@"Menlo";for(TTerminalView *terminal in controller.terminals)[terminal reloadAppearance];}
            NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:0.025];while(deadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
            NSUInteger active=0,cursors=0,displayCursors=0,compositedCursors=0;for(TTerminalView *terminal in controller.terminals){active+=terminal.activeTerminal;cursors+=terminal.renderSnapshot.cursorVisible;displayCursors+=[terminal.diagnosticState[@"displayCursorVisible"] boolValue];compositedCursors+=[terminal.diagnosticState[@"compositedCursorVisible"] boolValue];}
            NSUInteger expectedCursors=controller.window.isKeyWindow?1:0;if(controller.terminal!=target||controller.window.firstResponder!=target||active!=1||cursors!=expectedCursors||displayCursors!=expectedCursors||compositedCursors!=expectedCursors){[controller.window close];fprintf(stderr,"renderer-reliability-self-test failed stage=cursor requested=%s cycle=%lu active=%lu snapshots=%lu displayed=%lu composited=%lu key=%s\n",requested.UTF8String,(unsigned long)cycle,(unsigned long)active,(unsigned long)cursors,(unsigned long)displayCursors,(unsigned long)compositedCursors,controller.window.isKeyWindow?"yes":"no");return 111;}
        }
        [controller.window orderOut:nil];for(TTerminalView *terminal in controller.terminals)[terminal recoverPresentationAfterLifecycleChange];[controller.window orderFront:nil];for(TTerminalView *terminal in controller.terminals)[terminal recoverPresentationAfterLifecycleChange];lifecycleRecoveries+=controller.terminals.count*2;
        NSDate *recoveryDeadline=[NSDate dateWithTimeIntervalSinceNow:0.08];while(recoveryDeadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
        for(NSUInteger index=0;index<controller.terminals.count;index++){TTerminalView *terminal=controller.terminals[index];if(![[terminal visibleText] containsString:[NSString stringWithFormat:@"PHASE5-PANE-%lu",(unsigned long)index]]){[controller.window close];fprintf(stderr,"renderer-reliability-self-test failed stage=state requested=%s pane=%lu\n",requested.UTF8String,(unsigned long)index);return 112;}if([terminal.diagnosticState[@"renderer"] isEqual:@"metal"]){NSDictionary *scheduler=[terminal metalSchedulerDiagnosticsForRendererSelfTest];if([scheduler[@"pendingSnapshots"] unsignedIntegerValue]>1||[scheduler[@"inFlightFrames"] unsignedIntegerValue]>1||[scheduler[@"generationReversals"] unsignedIntegerValue]){[controller.window close];fprintf(stderr,"renderer-reliability-self-test failed stage=scheduler stats=%s\n",scheduler.description.UTF8String);return 113;}}[terminal stopShellTerminating:YES];}
        [controller.window close];
    }
    fprintf(stdout,"renderer-reliability-self-test ok renderers=%lu metal-active=%lu panes=3 focus-switches=%lu lifecycle-recoveries=%lu state-preserved=yes cursor-owner=exactly-one\n",(unsigned long)requestedRenderers.count,(unsigned long)metalRuns,(unsigned long)focusSwitches,(unsigned long)lifecycleRecoveries);return 0;
}

static int TRunPhase6FieldSelfTest(void) {
    [TApplication sharedApplication];NSArray<NSString *> *requestedRenderers=getenv("CI")?@[@"appkit"]:@[@"appkit",@"metal"];
    NSUInteger recoveries=0,metalRuns=0;NSArray<NSString *> *reasons=@[@"window-screen",@"window-backing-scale",@"window-visible",NSWorkspaceDidWakeNotification,NSWorkspaceScreensDidWakeNotification,NSApplicationDidChangeScreenParametersNotification];
    for(NSString *requested in requestedRenderers){TConfig *config=[TConfig new];config.renderer=requested;config.blur=NO;config.tabAnimations=NO;config.shell=@"/usr/bin/true";config.shellArguments=@[];NSWindow *window=[[NSWindow alloc]initWithContentRect:NSMakeRect(0,0,920,620) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];window.releasedWhenClosed=NO;TTerminalView *terminal=[[TTerminalView alloc]initWithFrame:window.contentView.bounds config:config];terminal.activeTerminal=YES;terminal.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;window.contentView=terminal;[window makeFirstResponder:terminal];[window orderFront:nil];[window makeKeyWindow];NSString *actual=terminal.diagnosticState[@"renderer"];
        if([requested isEqual:@"metal"]&&![actual isEqual:@"metal"]){if([terminal.diagnosticState[@"metalFailed"] boolValue]){[window close];continue;}[window close];fputs("phase6-field-self-test failed stage=metal-selection\n",stderr);return 140;}if([actual isEqual:@"metal"])metalRuns++;
        [terminal consumeData:[@"PHASE6-FIELD ASCII λ漢字🙂 👩🏽‍💻 é \033[38;2;89;194;255mcolour\033[0m\r\n" dataUsingEncoding:NSUTF8StringEncoding]];[terminal setMarkedText:@"かな漢字" selectedRange:NSMakeRange(4,0) replacementRange:NSMakeRange(NSNotFound,0)];if(!terminal.hasMarkedText){[window close];fputs("phase6-field-self-test failed stage=ime-marked\n",stderr);return 141;}[terminal unmarkText];if(terminal.hasMarkedText){[window close];fputs("phase6-field-self-test failed stage=ime-unmark\n",stderr);return 142;}terminal.accessibilityValue=terminal.visibleText;if(![[terminal.accessibilityValue description] containsString:@"PHASE6-FIELD"]){[window close];fputs("phase6-field-self-test failed stage=accessibility-value\n",stderr);return 143;}
        NSUInteger initialRecoveries=[terminal.diagnosticState[@"presentationRecoveryCount"] unsignedIntegerValue];for(NSUInteger cycle=0;cycle<48;cycle++){if(cycle%8==0)[window setContentSize:NSMakeSize(820+(cycle%4)*37,540+(cycle%5)*29)];NSString *reason=reasons[cycle%reasons.count];[terminal recoverPresentationAfterLifecycleChange:reason];recoveries++;NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:0.012];while(deadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];}
        NSDictionary *state=terminal.diagnosticState;BOOL content=[terminal.visibleText containsString:@"PHASE6-FIELD"],recoveryCount=[state[@"presentationRecoveryCount"] unsignedIntegerValue]>=initialRecoveries+48,reason=[reasons containsObject:state[@"lastPresentationRecovery"]],renderer=[state[@"renderer"] isEqual:actual],cursor=terminal.renderSnapshot.cursorVisible==window.isKeyWindow;if(!content||!recoveryCount||!reason||!renderer||!cursor){[window close];fprintf(stderr,"phase6-field-self-test failed stage=continuity requested=%s state=%s\n",requested.UTF8String,state.description.UTF8String);return 144;}if([actual isEqual:@"metal"]){uint64_t generation=[terminal presentFrameForBenchmark];if(!TWaitForMetalGeneration(terminal,generation,3)){[window close];fputs("phase6-field-self-test failed stage=metal-present\n",stderr);return 145;}NSDictionary *scheduler=[terminal metalSchedulerDiagnosticsForRendererSelfTest];if([scheduler[@"pendingSnapshots"] unsignedIntegerValue]>1||[scheduler[@"maximumInFlightFrames"] unsignedIntegerValue]>1||[scheduler[@"generationReversals"] unsignedIntegerValue]){[window close];fprintf(stderr,"phase6-field-self-test failed stage=scheduler state=%s\n",scheduler.description.UTF8String);return 146;}}[window close];}
    TAppDelegate *delegate=[TAppDelegate new];delegate.config=[TConfig new];delegate.windows=[NSMutableArray array];NSDictionary *report=[delegate rendererFieldReport];NSData *reportData=[NSJSONSerialization dataWithJSONObject:report options:0 error:nil];NSString *reportText=reportData?[[NSString alloc]initWithData:reportData encoding:NSUTF8StringEncoding]:nil;NSDictionary *privacy=report[@"privacy"];if(![report[@"ok"] boolValue]||[report[@"schemaVersion"] unsignedIntegerValue]!=4||[privacy[@"terminalContentIncluded"] boolValue]||[privacy[@"workingDirectoriesIncluded"] boolValue]||[privacy[@"configPathIncluded"] boolValue]||[privacy[@"displayNamesIncluded"] boolValue]||[reportText containsString:@"PHASE6-FIELD"]){fputs("phase6-field-self-test failed stage=privacy-report\n",stderr);return 147;}
    fprintf(stdout,"phase6-field-self-test ok renderers=%lu metal-active=%lu lifecycle-recoveries=%lu unicode=yes ime=yes accessibility-value=yes state-preserved=yes privacy-report=no-terminal-content\n",(unsigned long)requestedRenderers.count,(unsigned long)metalRuns,(unsigned long)recoveries);return 0;
}

static int TRunPhase7ProductionSelfTest(void) {
    [TApplication sharedApplication];TConfig *config=[TConfig new];config.renderer=@"metal";config.blur=NO;config.tabAnimations=NO;config.shell=@"/usr/bin/true";config.shellArguments=@[];
    setenv("TERMATICA_METAL_FORCE_FAILURE","1",1);NSWindow *window=[[NSWindow alloc]initWithContentRect:NSMakeRect(0,0,900,600) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];window.releasedWhenClosed=NO;TTerminalView *terminal=[[TTerminalView alloc]initWithFrame:window.contentView.bounds config:config];window.contentView=terminal;[window orderFront:nil];unsetenv("TERMATICA_METAL_FORCE_FAILURE");
    NSDictionary *initial=terminal.diagnosticState;if(![initial[@"requestedRenderer"] isEqual:@"metal"]||![initial[@"renderer"] isEqual:@"appkit"]||![initial[@"metalQuarantined"] boolValue]||[initial[@"metalFailureCount"] unsignedIntegerValue]!=1||![initial[@"lastMetalFailureStage"] isEqual:@"initialization"]){[window close];fprintf(stderr,"phase7-production-self-test failed stage=initial-quarantine state=%s\n",initial.description.UTF8String);return 148;}
    [terminal consumeData:[@"PHASE7-QUARANTINE ASCII λ漢字🙂 👩🏽‍💻 é\r\n" dataUsingEncoding:NSUTF8StringEncoding]];NSUInteger baseline=[initial[@"metalQuarantineBypassCount"] unsignedIntegerValue];for(NSUInteger cycle=0;cycle<64;cycle++)[terminal recoverPresentationAfterLifecycleChange:[NSString stringWithFormat:@"phase7-cycle-%lu",(unsigned long)cycle]];
    NSDictionary *quarantined=terminal.diagnosticState;if(![quarantined[@"renderer"] isEqual:@"appkit"]||[quarantined[@"metalFailureCount"] unsignedIntegerValue]!=1||[quarantined[@"metalQuarantineBypassCount"] unsignedIntegerValue]<baseline+64||![quarantined[@"metalRetryRequiresExplicitAction"] boolValue]||![[terminal visibleText] containsString:@"PHASE7-QUARANTINE"]){[window close];fprintf(stderr,"phase7-production-self-test failed stage=bounded-recovery state=%s\n",quarantined.description.UTF8String);return 149;}
    config.renderer=@"appkit";[terminal reloadAppearance];NSDictionary *reset=terminal.diagnosticState;if(![reset[@"requestedRenderer"] isEqual:@"appkit"]||![reset[@"renderer"] isEqual:@"appkit"]||[reset[@"metalQuarantined"] boolValue]||![[terminal visibleText] containsString:@"PHASE7-QUARANTINE"]){[window close];fprintf(stderr,"phase7-production-self-test failed stage=explicit-reset state=%s\n",reset.description.UTF8String);return 150;}
    NSUInteger metalRuns=0,runtimeRecoveries=0;if(!getenv("CI")){config.renderer=@"metal";[terminal reloadAppearance];NSDictionary *metal=terminal.diagnosticState;if([metal[@"renderer"] isEqual:@"metal"]){metalRuns=1;uint64_t generation=[terminal presentFrameForBenchmark];if(!TWaitForMetalGeneration(terminal,generation,3)){[window close];fputs("phase7-production-self-test failed stage=metal-retry-present\n",stderr);return 151;}setenv("TERMATICA_METAL_FORCE_COMMAND_FAILURE","1",1);[terminal presentFrameForBenchmark];NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:3];while([terminal.diagnosticState[@"renderer"] isEqual:@"metal"]&&deadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];unsetenv("TERMATICA_METAL_FORCE_COMMAND_FAILURE");NSDictionary *runtime=terminal.diagnosticState;if(![runtime[@"renderer"] isEqual:@"appkit"]||![runtime[@"metalQuarantined"] boolValue]||![runtime[@"lastMetalFailureStage"] isEqual:@"runtime"]||[runtime[@"metalFailureCount"] unsignedIntegerValue]!=2||![[terminal visibleText] containsString:@"PHASE7-QUARANTINE"]){[window close];fprintf(stderr,"phase7-production-self-test failed stage=runtime-fallback state=%s\n",runtime.description.UTF8String);return 152;}NSUInteger runtimeBaseline=[runtime[@"metalQuarantineBypassCount"] unsignedIntegerValue];for(NSUInteger cycle=0;cycle<32;cycle++){[terminal recoverPresentationAfterLifecycleChange:@"phase7-runtime-quarantine"];runtimeRecoveries++;}NSDictionary *stable=terminal.diagnosticState;if([stable[@"metalFailureCount"] unsignedIntegerValue]!=2||[stable[@"metalQuarantineBypassCount"] unsignedIntegerValue]<runtimeBaseline+32){[window close];fprintf(stderr,"phase7-production-self-test failed stage=runtime-bounded state=%s\n",stable.description.UTF8String);return 153;}}}
    TAppDelegate *delegate=[TAppDelegate new];delegate.config=[TConfig new];delegate.windows=[NSMutableArray array];NSDictionary *report=[delegate rendererFieldReport],*policy=report[@"rolloutPolicy"],*privacy=report[@"privacy"];if([report[@"schemaVersion"] unsignedIntegerValue]!=4||![policy[@"defaultRenderer"] isEqual:@"appkit"]||![policy[@"metalOptIn"] boolValue]||[policy[@"defaultChangeEligible"] boolValue]||[privacy[@"terminalContentIncluded"] boolValue]){[window close];fprintf(stderr,"phase7-production-self-test failed stage=report-policy report=%s\n",report.description.UTF8String);return 154;}
    [window close];fprintf(stdout,"phase7-production-self-test ok initialization-failures=1 quarantine-recoveries=64 runtime-metal-active=%lu runtime-recoveries=%lu retry=explicit-action state-preserved=yes default=appkit report-schema=4\n",(unsigned long)metalRuns,(unsigned long)runtimeRecoveries);return 0;
}

static int TRunPhase8RecoverySelfTest(void) {
    [TApplication sharedApplication];BOOL ci=getenv("CI")!=NULL;NSMutableArray<NSWindow *> *nativeWindows=[NSMutableArray array];NSMutableArray<TTerminalView *> *terminals=[NSMutableArray array];
    for(NSUInteger index=0;index<3;index++){TConfig *config=[TConfig new];config.renderer=(ci&&index!=1)?@"appkit":@"metal";config.blur=NO;config.tabAnimations=NO;config.shell=@"/usr/bin/true";config.shellArguments=@[];if(index==1)setenv("TERMATICA_METAL_FORCE_FAILURE","1",1);NSWindow *window=[[NSWindow alloc]initWithContentRect:NSMakeRect(0,0,760,480) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];window.releasedWhenClosed=NO;TTerminalView *terminal=[[TTerminalView alloc]initWithFrame:window.contentView.bounds config:config];window.contentView=terminal;[window orderFront:nil];if(index==1)unsetenv("TERMATICA_METAL_FORCE_FAILURE");[terminal consumeData:[[NSString stringWithFormat:@"PHASE8-PANE-%lu λ漢🙂\r\n",(unsigned long)index] dataUsingEncoding:NSUTF8StringEncoding]];[nativeWindows addObject:window];[terminals addObject:terminal];}
    TTerminalView *left=terminals[0],*failed=terminals[1],*right=terminals[2];NSDictionary *failedState=failed.diagnosticState;if(![failedState[@"renderer"] isEqual:@"appkit"]||![failedState[@"metalQuarantined"] boolValue]||![failedState[@"metalRetryAvailable"] boolValue]){for(NSWindow *window in nativeWindows)[window close];fprintf(stderr,"phase8-recovery-self-test failed stage=forced-quarantine state=%s\n",failedState.description.UTF8String);return 155;}
    NSString *leftRenderer=left.diagnosticState[@"renderer"],*rightRenderer=right.diagnosticState[@"renderer"];NSUInteger leftFailures=[left.diagnosticState[@"metalFailureCount"] unsignedIntegerValue],rightFailures=[right.diagnosticState[@"metalFailureCount"] unsignedIntegerValue],leftAttempts=[left.diagnosticState[@"metalRetryAttemptCount"] unsignedIntegerValue],rightAttempts=[right.diagnosticState[@"metalRetryAttemptCount"] unsignedIntegerValue];
    TWindowController *controller=[TWindowController new];controller.terminals=terminals;TAppDelegate *delegate=[TAppDelegate new];delegate.config=failed.config;delegate.windows=[NSMutableArray arrayWithObject:controller];NSDictionary *before=[delegate rendererFieldReport],*beforeHealth=before[@"health"];if([before[@"schemaVersion"] unsignedIntegerValue]!=4||[beforeHealth[@"quarantinedPanes"] unsignedIntegerValue]<1||[before[@"panes"] count]!=3){for(NSWindow *window in nativeWindows)[window close];fputs("phase8-recovery-self-test failed stage=aggregate-before\n",stderr);return 156;}
    setenv("TERMATICA_METAL_FORCE_FAILURE","1",1);NSDictionary *blockedRetry=[delegate rendererRetryReport];unsetenv("TERMATICA_METAL_FORCE_FAILURE");NSDictionary *blockedState=failed.diagnosticState,*blockedLeft=left.diagnosticState,*blockedRight=right.diagnosticState;BOOL blockedIsolation=[leftRenderer isEqual:blockedLeft[@"renderer"]]&&[rightRenderer isEqual:blockedRight[@"renderer"]]&&leftFailures==[blockedLeft[@"metalFailureCount"] unsignedIntegerValue]&&rightFailures==[blockedRight[@"metalFailureCount"] unsignedIntegerValue]&&leftAttempts==[blockedLeft[@"metalRetryAttemptCount"] unsignedIntegerValue]&&rightAttempts==[blockedRight[@"metalRetryAttemptCount"] unsignedIntegerValue];BOOL blockedAccounting=[blockedRetry[@"attempted"] unsignedIntegerValue]==1&&[blockedRetry[@"recovered"] unsignedIntegerValue]==0&&[blockedRetry[@"stillQuarantined"] unsignedIntegerValue]==1&&[blockedRetry[@"unchanged"] unsignedIntegerValue]==2&&[blockedState[@"metalRetryAttemptCount"] unsignedIntegerValue]==1&&[blockedState[@"metalQuarantined"] boolValue];
    if(!blockedIsolation||!blockedAccounting){for(NSWindow *window in nativeWindows)[window close];fprintf(stderr,"phase8-recovery-self-test failed stage=isolated-failed-retry retry=%s state=%s\n",blockedRetry.description.UTF8String,blockedState.description.UTF8String);return 157;}
    NSDictionary *retry=[delegate rendererRetryReport];NSDictionary *afterFailed=failed.diagnosticState,*afterLeft=left.diagnosticState,*afterRight=right.diagnosticState;BOOL isolated=[leftRenderer isEqual:afterLeft[@"renderer"]]&&[rightRenderer isEqual:afterRight[@"renderer"]]&&leftFailures==[afterLeft[@"metalFailureCount"] unsignedIntegerValue]&&rightFailures==[afterRight[@"metalFailureCount"] unsignedIntegerValue]&&leftAttempts==[afterLeft[@"metalRetryAttemptCount"] unsignedIntegerValue]&&rightAttempts==[afterRight[@"metalRetryAttemptCount"] unsignedIntegerValue];BOOL content=[[left visibleText] containsString:@"PHASE8-PANE-0"]&&[[failed visibleText] containsString:@"PHASE8-PANE-1"]&&[[right visibleText] containsString:@"PHASE8-PANE-2"];BOOL accounting=[retry[@"attempted"] unsignedIntegerValue]==1&&[retry[@"unchanged"] unsignedIntegerValue]==2&&[afterFailed[@"metalRetryAttemptCount"] unsignedIntegerValue]==2;
    if(!isolated||!content||!accounting){for(NSWindow *window in nativeWindows)[window close];fprintf(stderr,"phase8-recovery-self-test failed stage=isolated-retry retry=%s state=%s\n",retry.description.UTF8String,afterFailed.description.UTF8String);return 158;}
    NSDictionary *after=[delegate rendererFieldReport],*health=after[@"health"];if([health[@"metalRetryAttemptCount"] unsignedIntegerValue]!=2||[health[@"metalSuccessfulRetryCount"] unsignedIntegerValue]!=[retry[@"recovered"] unsignedIntegerValue]){for(NSWindow *window in nativeWindows)[window close];fputs("phase8-recovery-self-test failed stage=aggregate-after\n",stderr);return 159;}
    for(NSWindow *window in nativeWindows)[window close];fprintf(stdout,"phase8-recovery-self-test ok panes=3 failed-retry-isolated=yes attempts=2 recovered=%lu still-quarantined=%lu healthy-panes-unchanged=yes state-preserved=yes report-schema=4\n",(unsigned long)[retry[@"recovered"] unsignedIntegerValue],(unsigned long)[retry[@"stillQuarantined"] unsignedIntegerValue]);return 0;
}

static int TRunPhase9FieldQualificationSelfTest(void) {
    [TApplication sharedApplication];NSMutableArray<NSWindow *> *nativeWindows=[NSMutableArray array];NSMutableArray<TTerminalView *> *terminals=[NSMutableArray array];NSArray *renderers=getenv("CI")?@[@"appkit",@"appkit"]:@[@"metal",@"appkit"];
    for(NSUInteger index=0;index<renderers.count;index++){TConfig *config=[TConfig new];config.renderer=renderers[index];config.blur=NO;config.tabAnimations=NO;config.shell=@"/usr/bin/true";config.shellArguments=@[];NSWindow *window=[[NSWindow alloc]initWithContentRect:NSMakeRect(0,0,820,520) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];window.releasedWhenClosed=NO;TTerminalView *terminal=[[TTerminalView alloc]initWithFrame:window.contentView.bounds config:config];window.contentView=terminal;[window orderFront:nil];[terminal consumeData:[[NSString stringWithFormat:@"PHASE9-FIELD-PANE-%lu λ漢🙂 👩🏽‍💻\r\n",(unsigned long)index] dataUsingEncoding:NSUTF8StringEncoding]];for(NSUInteger cycle=0;cycle<20;cycle++){[terminal recoverPresentationAfterLifecycleChange:@"window-screen"];[terminal recoverPresentationAfterLifecycleChange:@"window-backing-scale"];}[nativeWindows addObject:window];[terminals addObject:terminal];}
    TWindowController *controller=[TWindowController new];controller.terminals=terminals;TAppDelegate *delegate=[TAppDelegate new];delegate.config=terminals.firstObject.config;delegate.windows=[NSMutableArray arrayWithObject:controller];[delegate recordFieldEvent:@"phase9-start"];[delegate recoverPresentations:[NSNotification notificationWithName:NSWorkspaceDidWakeNotification object:nil]];[delegate recoverPresentations:[NSNotification notificationWithName:NSWorkspaceScreensDidWakeNotification object:nil]];[delegate recoverPresentations:[NSNotification notificationWithName:NSApplicationDidChangeScreenParametersNotification object:nil]];
    NSDictionary *report=[delegate rendererFieldReport],*evidence=report[@"fieldEvidence"],*qualification=report[@"fieldQualification"],*gates=qualification[@"gates"],*privacy=report[@"privacy"];NSData *data=[NSJSONSerialization dataWithJSONObject:report options:0 error:nil];NSString *text=data?[[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding]:@"";BOOL contentPreserved=YES;for(NSUInteger index=0;index<terminals.count;index++)contentPreserved&=[[terminals[index] visibleText] containsString:[NSString stringWithFormat:@"PHASE9-FIELD-PANE-%lu",(unsigned long)index]];
    BOOL factual=[report[@"schemaVersion"] unsignedIntegerValue]==4&&[qualification[@"evidenceSource"] isEqual:@"observed-runtime-events"]&&![qualification[@"syntheticEvidenceAccepted"] boolValue]&&![qualification[@"defaultChangeEligible"] boolValue]&&![gates[@"physicalVisualInspectionConfirmed"] boolValue]&&[evidence[@"screenTransitionEvents"] unsignedIntegerValue]>=40&&[evidence[@"backingScaleEvents"] unsignedIntegerValue]>=40&&[evidence[@"wakeEvents"] unsignedIntegerValue]>=1&&[evidence[@"screenWakeEvents"] unsignedIntegerValue]>=1&&[evidence[@"displayParameterEvents"] unsignedIntegerValue]>=1;
    BOOL private=![privacy[@"terminalContentIncluded"] boolValue]&&![privacy[@"workingDirectoriesIncluded"] boolValue]&&![privacy[@"configPathIncluded"] boolValue]&&![privacy[@"displayNamesIncluded"] boolValue]&&![text containsString:@"PHASE9-FIELD-PANE"];
    if(!factual||!private||!contentPreserved){for(NSWindow *window in nativeWindows)[window close];fprintf(stderr,"phase9-field-self-test failed stage=live-report report=%s\n",report.description.UTF8String);return 160;}
    NSDictionary *syntheticEvidence=@{@"evidenceSource":@"synthetic-test",@"processArchitecture":TRuntimeArchitecture(),@"translated":@(TProcessIsTranslated()),@"metalPanes":@2,@"quarantinedPanes":@0,@"maximumDisplayCount":@2,@"displayCountChanges":@3,@"observedBackingScaleChanges":@4,@"observedScreenChanges":@5,@"wakeEvents":@2,@"screenWakeEvents":@2,@"observedRefreshRateCount":@2};NSDictionary *synthetic=TFieldQualification(syntheticEvidence);NSArray *blockers=synthetic[@"blockers"];BOOL refusesSynthetic=[synthetic[@"evidenceSource"] isEqual:@"synthetic-test"]&&![synthetic[@"syntheticEvidenceAccepted"] boolValue]&&![synthetic[@"defaultChangeEligible"] boolValue]&&[blockers containsObject:@"physicalVisualInspectionConfirmed"]&&([blockers containsObject:@"intelNativeObserved"]||[blockers containsObject:@"appleSiliconNativeObserved"]);
    for(NSWindow *window in nativeWindows)[window close];if(!refusesSynthetic){fprintf(stderr,"phase9-field-self-test failed stage=synthetic-boundary qualification=%s\n",synthetic.description.UTF8String);return 161;}fprintf(stdout,"phase9-field-self-test ok panes=2 screen-events=%lu scale-events=%lu wake-events=%lu privacy=yes synthetic-proof-rejected=yes default=appkit report-schema=4\n",(unsigned long)[evidence[@"screenTransitionEvents"] unsignedIntegerValue],(unsigned long)[evidence[@"backingScaleEvents"] unsignedIntegerValue],(unsigned long)([evidence[@"wakeEvents"] unsignedIntegerValue]+[evidence[@"screenWakeEvents"] unsignedIntegerValue]));return 0;
}

static NSDictionary *TPhase10FixtureReport(NSString *architecture,NSDictionary *overrides) {
    NSMutableDictionary *evidence=[@{@"evidenceSource":@"observed-runtime-events",@"fieldSessionIdentifier":[NSString stringWithFormat:@"phase10-%@-session",architecture],@"sessionSeconds":@900,@"processArchitecture":architecture,@"translated":@NO,@"minimumDisplayCount":@1,@"maximumDisplayCount":@1,@"observedDisplayCountCount":@1,@"observedScaleCount":@1,@"observedRefreshRateCount":@1,@"displayParameterEvents":@0,@"displayCountChanges":@0,@"wakeEvents":@0,@"screenWakeEvents":@0,@"screenTransitionEvents":@0,@"backingScaleEvents":@0,@"observedScreenChanges":@0,@"observedBackingScaleChanges":@0,@"metalPanes":@1,@"quarantinedPanes":@0} mutableCopy];[evidence addEntriesFromDictionary:overrides?:@{}];return @{@"schemaVersion":@4,@"generatedAt":@"2026-08-13T00:00:00Z",@"app":@{@"version":@"1.12.0",@"build":@"62"},@"fieldEvidence":evidence};
}

static int TRunPhase10CampaignSelfTest(void) {
    NSDictionary *apple=TFieldCampaignEnvelope(TPhase10FixtureReport(@"arm64",@{@"maximumDisplayCount":@2,@"observedDisplayCountCount":@2,@"displayCountChanges":@1,@"observedScaleCount":@2,@"observedRefreshRateCount":@2,@"displayParameterEvents":@3,@"wakeEvents":@1,@"screenTransitionEvents":@1,@"backingScaleEvents":@1,@"observedScreenChanges":@1,@"observedBackingScaleChanges":@1})),*intel=TFieldCampaignEnvelope(TPhase10FixtureReport(@"x86_64",@{@"screenWakeEvents":@1}));NSDictionary *valid=TValidateFieldCampaignEnvelope(apple);if(![valid[@"ok"] boolValue]||[valid[@"digest"] length]!=64){fprintf(stderr,"phase10-campaign-self-test failed stage=valid-envelope result=%s\n",valid.description.UTF8String);return 162;}
    NSMutableDictionary *tampered=[apple mutableCopy];NSMutableDictionary *payload=[apple[@"payload"] mutableCopy],*evidence=[payload[@"fieldEvidence"] mutableCopy];evidence[@"displayCountChanges"]=@99;payload[@"fieldEvidence"]=evidence;tampered[@"payload"]=payload;NSDictionary *tamperResult=TValidateFieldCampaignEnvelope(tampered);if([tamperResult[@"ok"] boolValue]||![tamperResult[@"error"] isEqual:@"digest-mismatch"]){fprintf(stderr,"phase10-campaign-self-test failed stage=tamper result=%s\n",tamperResult.description.UTF8String);return 163;}
    NSDictionary *synthetic=TFieldCampaignEnvelope(TPhase10FixtureReport(@"arm64",@{@"evidenceSource":@"synthetic-test",@"maximumDisplayCount":@2,@"displayCountChanges":@1,@"observedRefreshRateCount":@2,@"wakeEvents":@1,@"observedScreenChanges":@1,@"observedBackingScaleChanges":@1})),*syntheticResult=TValidateFieldCampaignEnvelope(synthetic);if([syntheticResult[@"ok"] boolValue]||![syntheticResult[@"error"] isEqual:@"non-observed-source"]){fprintf(stderr,"phase10-campaign-self-test failed stage=synthetic result=%s\n",syntheticResult.description.UTF8String);return 164;}
    NSDictionary *appleReexport=TFieldCampaignEnvelope(TPhase10FixtureReport(@"arm64",@{@"sessionSeconds":@1200,@"maximumDisplayCount":@2,@"observedDisplayCountCount":@2,@"displayCountChanges":@2,@"observedScaleCount":@2,@"observedRefreshRateCount":@2,@"displayParameterEvents":@4,@"wakeEvents":@1,@"screenTransitionEvents":@2,@"backingScaleEvents":@2,@"observedScreenChanges":@2,@"observedBackingScaleChanges":@2}));NSDictionary *aggregate=TAggregateFieldCampaignReports(@[apple,intel,apple,appleReexport,tampered,synthetic]),*gates=aggregate[@"gates"];NSArray *blockers=aggregate[@"blockers"];BOOL correct=[aggregate[@"inputReports"] unsignedIntegerValue]==6&&[aggregate[@"acceptedReports"] unsignedIntegerValue]==2&&[aggregate[@"duplicateReports"] unsignedIntegerValue]==2&&[aggregate[@"rejectedReports"] count]==2&&[aggregate[@"fieldEvidenceComplete"] boolValue]&&![aggregate[@"defaultRendererChangeEligible"] boolValue]&&[aggregate[@"operatorReviewRequired"] boolValue]&&[blockers isEqual:@[@"physicalVisualInspectionConfirmed"]]&&[gates[@"appleSiliconNativeObserved"] boolValue]&&[gates[@"intelNativeObserved"] boolValue];NSData *data=TCanonicalJSON(aggregate);NSString *text=data?[[NSString alloc]initWithData:data encoding:NSUTF8StringEncoding]:@"";BOOL private=![text containsString:@"terminal text"]&&![text containsString:@"/Users/"]&&![text containsString:@"display name"];
    if(!correct||!private){fprintf(stderr,"phase10-campaign-self-test failed stage=aggregate result=%s\n",aggregate.description.UTF8String);return 165;}fprintf(stdout,"phase10-campaign-self-test ok accepted=2 duplicate=2 rejected=2 architectures=arm64+x86_64 tamper=rejected synthetic=rejected authenticity=not-asserted operator-review=required default=appkit\n");return 0;
}

static NSString *TPhase5Executable(NSString *name) {
    if([name hasPrefix:@"/"])return [NSFileManager.defaultManager isExecutableFileAtPath:name]?name:nil;
    NSString *path=NSProcessInfo.processInfo.environment[@"PATH"]?:@"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin";
    for(NSString *directory in [path componentsSeparatedByString:@":"]){NSString *candidate=[directory stringByAppendingPathComponent:name];if([NSFileManager.defaultManager isExecutableFileAtPath:candidate])return candidate;}
    return nil;
}

static BOOL TPhase5WaitForOutput(TTerminalView *terminal,NSArray<NSString *> *needles,NSTimeInterval timeout) {
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:timeout];while(deadline.timeIntervalSinceNow>0){NSString *text=terminal.visibleText;for(NSString *needle in needles)if([text localizedCaseInsensitiveContainsString:needle])return YES;[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];}return NO;
}

static int TRunTUICompatibilitySelfTest(void) {
    [TApplication sharedApplication];
    NSString *fixture=[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"termatica-phase5-%d.txt",getpid()]];NSString *fixtureText=@"TERMATICAPHASE5\nUnicode λ 漢字 🙂 👩🏽‍💻\nANSI colours and resize-safe terminal content\n";if(![fixtureText writeToFile:fixture atomically:YES encoding:NSUTF8StringEncoding error:nil])return 120;
    NSString *tmuxSocket=[NSString stringWithFormat:@"termatica-phase5-%d",getpid()];
    NSArray<NSDictionary *> *cases=@[
      @{@"name":@"zsh",@"command":@"zsh",@"args":@[@"-f"],@"needles":@[@"%"],@"input":@"printf '\\033[?1049hTERMATICAPHASE5-SHELL λ漢🙂\\033[?1049lSHELL-RESTORED\\n'; exit\r",@"after":@"SHELL-RESTORED"},
      @{@"name":@"resize",@"command":@"zsh",@"args":@[@"-f",@"-c",@"trap 'print -r -- WINCH-$(stty size)' WINCH; print -r -- RESIZE-READY-$(stty size); while true; do sleep 1; done"],@"needles":@[@"RESIZE-READY-"],@"resize":@YES},
      @{@"name":@"vim",@"command":@"vim",@"args":@[@"-Nu",@"NONE",@"-n",fixture],@"needles":@[@"TERMATICAPHASE5",@"~"],@"input":@":q!\r"},
      @{@"name":@"nvim",@"command":@"nvim",@"args":@[@"--clean",@"-n",fixture],@"needles":@[@"TERMATICAPHASE5",@"~"],@"input":@":q!\r"},
      @{@"name":@"tmux",@"command":@"tmux",@"args":@[@"-L",tmuxSocket,@"new-session",@"printf 'TERMATICAPHASE5-TMUX\\n'; exec zsh -f"],@"needles":@[@"TERMATICAPHASE5-TMUX"],@"input":@"exit\r"},
      @{@"name":@"less",@"command":@"less",@"args":@[fixture],@"needles":@[@"TERMATICAPHASE5"],@"input":@"q"},
      @{@"name":@"man",@"command":@"man",@"args":@[@"printf"],@"needles":@[@"PRINTF"],@"input":@"q"},
      @{@"name":@"top",@"command":@"top",@"args":@[@"-l",@"1",@"-n",@"1"],@"needles":@[@"Processes",@"Load Avg"]},
      @{@"name":@"htop",@"command":@"htop",@"args":@[],@"needles":@[@"F1",@"Help",@"CPU"],@"input":@"q"},
      @{@"name":@"ssh",@"command":@"ssh",@"args":@[@"-V"],@"needles":@[@"OpenSSH"]},
      @{@"name":@"codex",@"command":@"codex",@"args":@[@"--help"],@"needles":@[@"Print help",@"--no-alt-screen"]},
      @{@"name":@"codex-ui",@"command":@"codex",@"renderer":@"appkit",@"args":@[@"--no-alt-screen",@"--sandbox",@"read-only"],@"needles":@[@"OpenAI Codex",@"Ask Codex to do anything"],@"input":@"\003"},
      @{@"name":@"herdr-appkit",@"command":@"env",@"renderer":@"appkit",@"args":@[[NSString stringWithFormat:@"HERDR_SOCKET_PATH=/tmp/termatica-herdr-appkit-%d.sock",getpid()],[NSString stringWithFormat:@"HERDR_CLIENT_SOCKET_PATH=/tmp/termatica-herdr-appkit-client-%d.sock",getpid()],[NSString stringWithFormat:@"HERDR_CONFIG_PATH=/tmp/termatica-herdr-appkit-%d.toml",getpid()],@"herdr",@"--no-session"],@"needles":@[@"No workspaces yet",@"terminal workspace manager"],@"input":@"\003"},
      @{@"name":@"herdr-metal",@"command":@"env",@"renderer":@"metal",@"args":@[[NSString stringWithFormat:@"HERDR_SOCKET_PATH=/tmp/termatica-herdr-metal-%d.sock",getpid()],[NSString stringWithFormat:@"HERDR_CLIENT_SOCKET_PATH=/tmp/termatica-herdr-metal-client-%d.sock",getpid()],[NSString stringWithFormat:@"HERDR_CONFIG_PATH=/tmp/termatica-herdr-metal-%d.toml",getpid()],@"herdr",@"--no-session"],@"needles":@[@"No workspaces yet",@"terminal workspace manager"],@"input":@"\003"},
      @{@"name":@"claude",@"command":@"claude",@"args":@[@"--help"],@"needles":@[@"update|upgrade",@"available"]},
      @{@"name":@"gemini",@"command":@"gemini",@"args":@[@"--help"],@"needles":@[@"Show version number",@"Show help"]},
      @{@"name":@"opencode",@"command":@"opencode",@"args":@[@"--help"],@"needles":@[@"opencode",@"Usage"]},
      @{@"name":@"pi",@"command":@"pi",@"args":@[@"--no-extensions",@"--help"],@"needles":@[@"Built-in Tool Names",@"Read file contents"]},
      @{@"name":@"nano",@"command":@"nano",@"args":@[fixture],@"needles":@[@"TERMATICAPHASE5",@"Write Out"],@"input":@"\030"},
      @{@"name":@"btop",@"command":@"btop",@"args":@[],@"needles":@[@"cpu",@"mem",@"proc"],@"input":@"q"},
      @{@"name":@"yazi",@"command":@"yazi",@"args":@[fixture],@"needles":@[@"termatica-phase5"],@"input":@"q"},
      @{@"name":@"emacs",@"command":@"emacs",@"args":@[@"-Q",@"--no-window-system",fixture],@"needles":@[@"TERMATICAPHASE5"],@"input":@"\030\003"}
    ];
    NSMutableArray<NSString *> *passed=[NSMutableArray array],*skipped=[NSMutableArray array];
    for(NSDictionary *item in cases){NSString *name=item[@"name"],*executable=TPhase5Executable(item[@"command"]);if(!executable){[skipped addObject:name];continue;}TConfig *config=[TConfig new];config.renderer=item[@"renderer"]?:@"metal";config.blur=NO;config.shellIntegration=NO;config.shell=executable;config.shellArguments=item[@"args"];
        NSWindow *window=[[NSWindow alloc]initWithContentRect:NSMakeRect(0,0,900,600) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];window.releasedWhenClosed=NO;TTerminalView *terminal=[[TTerminalView alloc]initWithFrame:window.contentView.bounds config:config];terminal.activeTerminal=YES;window.contentView=terminal;[window makeFirstResponder:terminal];[window orderFront:nil];if(![terminal.diagnosticState[@"renderer"] isEqual:config.renderer]){[window close];[[NSFileManager defaultManager] removeItemAtPath:fixture error:nil];fprintf(stderr,"tui-compat-self-test failed stage=renderer-unavailable app=%s requested=%s actual=%s\n",name.UTF8String,config.renderer.UTF8String,[terminal.diagnosticState[@"renderer"] UTF8String]);return 124;}if(![terminal startShell]){[window close];[[NSFileManager defaultManager] removeItemAtPath:fixture error:nil];fprintf(stderr,"tui-compat-self-test failed stage=launch app=%s\n",name.UTF8String);return 121;}
        BOOL observed=TPhase5WaitForOutput(terminal,item[@"needles"],8);if(!observed){NSString *visible=terminal.visibleText;[terminal stopShellTerminating:YES];[window close];[[NSFileManager defaultManager] removeItemAtPath:fixture error:nil];fprintf(stderr,"tui-compat-self-test failed stage=output app=%s text=%s\n",name.UTF8String,visible.UTF8String);return 122;}
        if([item[@"resize"] boolValue]){NSUInteger beforeRows=[terminal.diagnosticState[@"rows"] unsignedIntegerValue],beforeColumns=[terminal.diagnosticState[@"columns"] unsignedIntegerValue];[terminal setFrameSize:NSMakeSize(1100,700)];if(!TPhase5WaitForOutput(terminal,@[@"WINCH-"],2)||([terminal.diagnosticState[@"rows"] unsignedIntegerValue]==beforeRows&&[terminal.diagnosticState[@"columns"] unsignedIntegerValue]==beforeColumns)){[terminal stopShellTerminating:YES];[window close];[[NSFileManager defaultManager] removeItemAtPath:fixture error:nil];fprintf(stderr,"tui-compat-self-test failed stage=resize app=%s\n",name.UTF8String);return 125;}}
        NSString *input=item[@"input"];if(input.length)[terminal sendString:input];NSString *after=item[@"after"];if(after.length&&!TPhase5WaitForOutput(terminal,@[after],2)){[terminal stopShellTerminating:YES];[window close];[[NSFileManager defaultManager] removeItemAtPath:fixture error:nil];fprintf(stderr,"tui-compat-self-test failed stage=restore app=%s\n",name.UTF8String);return 123;}NSDate *settle=[NSDate dateWithTimeIntervalSinceNow:0.08];while(settle.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:settle];[terminal stopShellTerminating:YES];[window close];[passed addObject:name];
    }
    NSString *tmux=TPhase5Executable(@"tmux");if(tmux)TRunTask(tmux,@[@"-L",tmuxSocket,@"kill-server"],nil,nil);[[NSFileManager defaultManager] removeItemAtPath:fixture error:nil];fprintf(stdout,"tui-compat-self-test ok passed=%s skipped=%s renderers=appkit+metal real-pty=yes\n",[passed componentsJoinedByString:@","].UTF8String,skipped.count?[skipped componentsJoinedByString:@","].UTF8String:"none");return 0;
}

static int TRunConfigWatcherSelfTest(void) {
    TConfig *config=[TConfig new];NSDictionary *themeFixture=@{@"background":@"#080B0D",@"foreground":@"#BFD3DE",@"cursor":@"#F2FAF8",@"accent":@"#67B7F7",@"panel":@"#0A1016",@"muted":@"#668092",@"selection":@"#23445A",@"palette":TStandardPaletteHex(),@"appearance":@{@"backgroundOpacity":@0.28,@"windowOpacity":@1,@"blur":@"on",@"hyprlandBlur":@"on"}};NSData *themeData=[NSJSONSerialization dataWithJSONObject:themeFixture options:0 error:nil];NSString *themePath=[[TEnsureDirectory(@"themes") stringByAppendingPathComponent:@"self-test"] stringByAppendingPathExtension:@"json"];if(![themeData writeToFile:themePath options:NSDataWritingAtomic error:nil])return 183;NSMutableDictionary *themed=[TReadJSONDictionaryAtPath(config.path) mutableCopy];themed[@"theme"]=@"self-test";NSMutableDictionary *themeColors=[themed[@"colors"] mutableCopy];for(NSString *key in @[@"background",@"foreground",@"cursor",@"accent",@"panel",@"muted",@"selection",@"palette"])themeColors[key]=@"theme";themed[@"colors"]=themeColors;NSMutableDictionary *themeTabs=[themed[@"tabs"] mutableCopy];themeTabs[@"hyprlandBlur"]=@"theme";themed[@"tabs"]=themeTabs;if(!TWriteJSONDictionary(themed,config.path,nil))return 183;[config reload];if(TRGB(config.background)!=0x080B0D||TRGB(config.foreground)!=0xBFD3DE||TRGB(config.panel)!=0x0A1016||!config.hyprlandBlur){fprintf(stderr,"config-watcher-self-test failed stage=theme-inheritance background=%06x foreground=%06x panel=%06x blur=%d\n",TRGB(config.background),TRGB(config.foreground),TRGB(config.panel),config.hyprlandBlur);return 183;}TAppDelegate *delegate=[TAppDelegate new];delegate.config=config;delegate.windows=[NSMutableArray array];[delegate reloadAll];[delegate reloadAllIfChanged];[delegate reloadAllIfChanged];NSDictionary *baseline=[delegate configReloadDiagnostics];if([baseline[@"applications"] unsignedIntegerValue]!=1||[baseline[@"skips"] unsignedIntegerValue]!=2){fprintf(stderr,"config-watcher-self-test failed stage=unchanged-dedupe diagnostics=%s\n",baseline.description.UTF8String);return 182;}[delegate startConfigWatcher];
    NSUInteger expectedApplications=1;double maximumReloadMilliseconds=0;
    for(NSNumber *size in @[@18,@23]){
        NSMutableDictionary *dictionary=[TReadJSONDictionaryAtPath(config.path) mutableCopy];dictionary[@"fontSize"]=size;NSError *error=nil;
        CFAbsoluteTime writeStarted=CFAbsoluteTimeGetCurrent();
        if(!TWriteJSONDictionary(dictionary,config.path,&error)){fprintf(stderr,"config-watcher-self-test failed stage=write error=%s\n",error.localizedDescription.UTF8String);return 180;}
        expectedApplications++;NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:0.5];
        while((config.fontSize!=size.doubleValue||[[delegate configReloadDiagnostics][@"applications"] unsignedIntegerValue]<expectedApplications)&&deadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        maximumReloadMilliseconds=MAX(maximumReloadMilliseconds,(CFAbsoluteTimeGetCurrent()-writeStarted)*1000.0);NSDate *settled=[NSDate dateWithTimeIntervalSinceNow:0.12];while(settled.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:settled];NSDictionary *diagnostics=[delegate configReloadDiagnostics];
        if(config.fontSize!=size.doubleValue||[diagnostics[@"applications"] unsignedIntegerValue]!=expectedApplications||maximumReloadMilliseconds>350){fprintf(stderr,"config-watcher-self-test failed stage=reload expected=%.0f actual=%.0f latency-ms=%.1f diagnostics=%s\n",size.doubleValue,config.fontSize,maximumReloadMilliseconds,diagnostics.description.UTF8String);return 181;}
    }
    NSData *validData=[NSData dataWithContentsOfFile:config.path];NSData *invalidData=[@"{\"fontSize\":" dataUsingEncoding:NSUTF8StringEncoding];if(![invalidData writeToFile:config.path options:NSDataWritingAtomic error:nil])return 184;expectedApplications++;NSDate *invalidDeadline=[NSDate dateWithTimeIntervalSinceNow:2];while([[delegate configReloadDiagnostics][@"applications"] unsignedIntegerValue]<expectedApplications&&invalidDeadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];if(config.fontSize!=23||TReadJSONDictionaryAtPath(config.path)||[[delegate configReloadDiagnostics][@"applications"] unsignedIntegerValue]!=expectedApplications){fprintf(stderr,"config-watcher-self-test failed stage=invalid-preservation font=%.0f diagnostics=%s\n",config.fontSize,delegate.configReloadDiagnostics.description.UTF8String);return 184;}if(![validData writeToFile:config.path options:NSDataWritingAtomic error:nil])return 185;expectedApplications++;NSDate *recoveryDeadline=[NSDate dateWithTimeIntervalSinceNow:2];while((!TReadJSONDictionaryAtPath(config.path)||[[delegate configReloadDiagnostics][@"applications"] unsignedIntegerValue]<expectedApplications)&&recoveryDeadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];if(config.fontSize!=23||[[delegate configReloadDiagnostics][@"applications"] unsignedIntegerValue]!=expectedApplications)return 185;
    NSDictionary *diagnostics=[delegate configReloadDiagnostics];fprintf(stdout,"config-watcher-self-test ok repeated-atomic-edits=2 maximum-reload-ms=%.1f invalid-preserved=yes last-good-recovered=yes theme-inheritance=yes selected-file-rearmed=yes applied=%lu unchanged-skipped=%lu\n",maximumReloadMilliseconds,(unsigned long)[diagnostics[@"applications"] unsignedIntegerValue],(unsigned long)[diagnostics[@"skips"] unsignedIntegerValue]);return 0;
}

static uint64_t TCampaignRandom(uint64_t *state) {uint64_t value=*state;value^=value<<13;value^=value>>7;value^=value<<17;*state=value;return value;}
static NSString *TValidateAppControlCampaign(TAppDelegate *delegate) {
    if(!delegate.windows.count)return @"no windows remain";NSDictionary *status=[delegate automationReply:@{@"action":@"status"}];if(![status[@"ok"] boolValue]||[status[@"windows"] count]!=delegate.windows.count)return @"automation status topology mismatch";
    for(TWindowController *controller in delegate.windows){if(!controller.terminals.count||controller.terminals.count>16)return @"terminal count outside campaign bounds";if(![controller.terminals containsObject:controller.terminal])return @"active terminal is not owned by its window";[controller layoutTabs];for(TTerminalView *terminal in controller.terminals){if(NSWidth(terminal.frame)>0&&NSHeight(terminal.frame)>0){TRenderSnapshot *snapshot=terminal.renderSnapshot;NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:0.35];while(!snapshot.isValid&&deadline.timeIntervalSinceNow>0){[terminal resizeGrid];[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];snapshot=terminal.renderSnapshot;}if(!snapshot.isValid)return [NSString stringWithFormat:@"invalid visible render snapshot after layout settled frame=%@ state=%@",NSStringFromRect(terminal.frame),terminal.diagnosticState];}if(terminal.splitAnchor&&(![controller.terminals containsObject:terminal.splitAnchor]||terminal.splitAnchor==terminal))return @"invalid split anchor";TTerminalView *ancestor=terminal;NSUInteger depth=0;while(ancestor.splitAnchor){ancestor=ancestor.splitAnchor;if(++depth>controller.terminals.count)return @"split anchor cycle";}}}
    return nil;
}
static int TRunAppControlCampaign(NSUInteger requestedActions,uint64_t requestedSeed) {
    [TApplication sharedApplication];NSUInteger actions=MAX((NSUInteger)200,MIN((NSUInteger)2000,requestedActions?:500));uint64_t seed=requestedSeed?:0x5445524d41544943ULL,state=seed;TConfig *config=[TConfig new];[config setPlugin:@"hyprland-layout" enabled:NO];config.shell=@"/bin/zsh";config.shellArguments=@[@"-f"];config.tabAnimations=NO;config.blur=NO;config.glow=config.scanlines=config.vignette=0;TAppDelegate *delegate=[TAppDelegate new];delegate.config=config;delegate.windows=[NSMutableArray array];delegate.extensions=[TExtensionHost new];delegate.extensions.config=config;NSApp.delegate=delegate;[delegate newWindowWithDirectory:nil command:@"printf 'campaign-ready\\n'"];[delegate reloadAll];
    NSMutableDictionary *profileA=[TReadJSONDictionaryAtPath(config.path) mutableCopy],*profileB=[profileA mutableCopy];profileA[@"renderer"]=@"metal";profileA[@"fontName"]=@"SF Mono";profileA[@"fontSize"]=@11;profileA[@"padding"]=@10;profileB[@"renderer"]=@"appkit";profileB[@"fontName"]=@"Monaco";profileB[@"fontSize"]=@12;profileB[@"padding"]=@12;NSError *profileError=nil;if(!TWriteJSONDictionary(profileA,TCanonicalConfigPath(@"campaign-a.json"),&profileError)||!TWriteJSONDictionary(profileB,TCanonicalConfigPath(@"campaign-b.json"),&profileError)||!TWriteSelectedConfigFilename(@"campaign-a.json",&profileError)){fprintf(stderr,"app-control-campaign failed stage=profiles error=%s\n",profileError.localizedDescription.UTF8String);return 191;}[delegate reloadAllIfChanged];[delegate reloadAllIfChanged];
    BOOL codexAvailable=TPhase5Executable(@"codex")!=nil;if(codexAvailable){[delegate automationReply:@{@"action":@"new-tab",@"text":@"codex --no-alt-screen"}];NSDate *startup=[NSDate dateWithTimeIntervalSinceNow:1.5];while(startup.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];for(NSString *name in @[@"campaign-b.json",@"campaign-a.json"]){TWriteSelectedConfigFilename(name,nil);NSUInteger before=[[delegate configReloadDiagnostics][@"applications"] unsignedIntegerValue];[delegate reloadAllIfChanged];[delegate reloadAllIfChanged];NSUInteger after=[[delegate configReloadDiagnostics][@"applications"] unsignedIntegerValue];if(after!=before+1){fprintf(stderr,"app-control-campaign failed stage=codex-config-dedupe profile=%s before=%lu after=%lu\n",name.UTF8String,(unsigned long)before,(unsigned long)after);return 192;}}[delegate automationReply:@{@"action":@"key",@"key":@"ctrl-c"}];}
    NSUInteger openedWindows=1,openedTabs=codexAvailable?1:0,openedSplits=0,closed=0,configSwitches=2,resizes=0,commands=1,focuses=0;NSArray *commandsToRun=@[@"printf 'unicode λ漢字🙂 é\\n'",@"printf '\\033[?2026hSYNC-LONG-0123456789\\rSYNC-SHORT\\033[K\\033[?2026l\\n'",@"tmux -V 2>/dev/null || true",@"ssh -V 2>&1",@"codex --help 2>/dev/null | head -n 2",@"vim --version 2>/dev/null | head -n 1",@"top -l 1 -n 0 2>/dev/null | head -n 2"];
    for(NSUInteger index=0;index<actions;index++){@autoreleasepool{NSUInteger total=0;for(TWindowController *window in delegate.windows)total+=window.terminals.count;NSUInteger operation=(NSUInteger)(TCampaignRandom(&state)%10);NSDictionary *reply=@{@"ok":@YES};
        if(operation==0&&delegate.windows.count<3){reply=[delegate automationReply:@{@"action":@"new-window",@"text":commandsToRun[TCampaignRandom(&state)%commandsToRun.count]}];openedWindows++;commands++;}
        else if(operation==1&&total<14){reply=[delegate automationReply:@{@"action":@"new-tab",@"text":commandsToRun[TCampaignRandom(&state)%commandsToRun.count]}];openedTabs++;commands++;}
        else if(operation==2&&total<14){reply=[delegate automationReply:@{@"action":@"split",@"direction":TCampaignRandom(&state)&1?@"vertical":@"horizontal",@"text":commandsToRun[TCampaignRandom(&state)%commandsToRun.count]}];openedSplits++;commands++;}
        else if(operation==3&&total>1){NSArray *targets=@[@"pane",@"tab",@"window"];NSString *target=targets[TCampaignRandom(&state)%targets.count];reply=[delegate automationReply:@{@"action":@"close",@"target":target}];if([reply[@"ok"] boolValue])closed++;else reply=@{@"ok":@YES};}
        else if(operation==4){reply=[delegate automationReply:@{@"action":@"focus",@"target":TCampaignRandom(&state)&1?@"next":@"previous"}];focuses++;}
        else if(operation==5){TWindowController *active=[delegate active];CGFloat width=640+(TCampaignRandom(&state)%561),height=380+(TCampaignRandom(&state)%421);[active.window setContentSize:NSMakeSize(width,height)];[active layoutTabs];resizes++;}
        else if(operation==6){NSString *name=(configSwitches++&1)?@"campaign-a.json":@"campaign-b.json";TWriteSelectedConfigFilename(name,nil);NSUInteger before=[[delegate configReloadDiagnostics][@"applications"] unsignedIntegerValue];[delegate reloadAllIfChanged];[delegate reloadAllIfChanged];if([[delegate configReloadDiagnostics][@"applications"] unsignedIntegerValue]!=before+1){fprintf(stderr,"app-control-campaign failed stage=config-dedupe action=%lu\n",(unsigned long)index);return 193;}}
        else if(operation==7){reply=[delegate automationReply:@{@"action":@"run",@"text":commandsToRun[TCampaignRandom(&state)%commandsToRun.count]}];commands++;}
        else if(operation==8){reply=[delegate automationReply:@{@"action":@"send",@"text":@"printf 'input-path-ok\\n'"}];[delegate automationReply:@{@"action":@"key",@"key":@"enter"}];commands++;}
        else {reply=[delegate automationReply:@{@"action":@"status"}];}
        if(![reply[@"ok"] boolValue]){fprintf(stderr,"app-control-campaign failed stage=action index=%lu operation=%lu error=%s\n",(unsigned long)index,(unsigned long)operation,[reply[@"error"] UTF8String]);return 194;}NSDate *tick=[NSDate dateWithTimeIntervalSinceNow:0.006];while(tick.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:tick];NSString *failure=TValidateAppControlCampaign(delegate);if(failure){fprintf(stderr,"app-control-campaign failed stage=invariant index=%lu reason=%s\n",(unsigned long)index,failure.UTF8String);return 195;}}}
    NSDate *settle=[NSDate dateWithTimeIntervalSinceNow:0.8];while(settle.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];NSString *failure=TValidateAppControlCampaign(delegate);if(failure){fprintf(stderr,"app-control-campaign failed stage=final reason=%s\n",failure.UTF8String);return 196;}NSDictionary *reloads=[delegate configReloadDiagnostics];for(TWindowController *controller in [delegate.windows copy]){for(TTerminalView *terminal in [controller.terminals copy])[terminal stopShellTerminating:YES];[controller.window close];}fprintf(stdout,"app-control-campaign ok seed=%llu actions=%lu windows-opened=%lu tabs-opened=%lu splits-opened=%lu closed=%lu focuses=%lu resizes=%lu commands=%lu config-switches=%lu reloads-applied=%lu duplicate-reloads-skipped=%lu codex=%s real-pty=yes\n",(unsigned long long)seed,(unsigned long)actions,(unsigned long)openedWindows,(unsigned long)openedTabs,(unsigned long)openedSplits,(unsigned long)closed,(unsigned long)focuses,(unsigned long)resizes,(unsigned long)commands,(unsigned long)configSwitches,(unsigned long)[reloads[@"applications"] unsignedIntegerValue],(unsigned long)[reloads[@"skips"] unsignedIntegerValue],codexAvailable?"exercised":"unavailable");return 0;
}

static int TRunPhase5Soak(NSTimeInterval requestedSeconds) {
    [TApplication sharedApplication];NSTimeInterval duration=MAX(1,MIN(1800,requestedSeconds>0?requestedSeconds:1800));TConfig *config=[TConfig new];config.renderer=@"metal";config.blur=NO;config.glow=config.scanlines=config.vignette=0;config.scrollback=10000;config.shell=@"/usr/bin/true";config.shellArguments=@[];
    NSWindow *window=[[NSWindow alloc]initWithContentRect:NSMakeRect(0,0,1000,700) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];window.releasedWhenClosed=NO;TTerminalView *terminal=[[TTerminalView alloc]initWithFrame:window.contentView.bounds config:config];terminal.activeTerminal=YES;window.contentView=terminal;[window orderFront:nil];if(![terminal.diagnosticState[@"renderer"] isEqual:@"metal"]){[window close];fputs("phase5-soak skipped metal=unavailable\n",stdout);return 0;}
    NSString *tinyPNG=@"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=";[terminal consumeData:[[NSString stringWithFormat:@"\033]1337;File=inline=1:%@\a",tinyPNG] dataUsingEncoding:NSUTF8StringEncoding]];NSData *pattern=[@"phase5 sustained ASCII λ漢字🙂 👩🏽‍💻 é \033[38;2;89;194;255mcolor\033[0m \033[4:3munderline\033[0m\r\n" dataUsingEncoding:NSUTF8StringEncoding];NSMutableData *chunk=[NSMutableData dataWithCapacity:16384];while(chunk.length+pattern.length<=16384)[chunk appendData:pattern];
    CFAbsoluteTime started=CFAbsoluteTimeGetCurrent(),deadline=started+duration;NSUInteger frames=0;uint64_t bytes=0;double memoryStart=TAppFootprintMiB(),memoryMaximum=memoryStart;while(CFAbsoluteTimeGetCurrent()<deadline){@autoreleasepool{[terminal consumeData:chunk];bytes+=chunk.length;uint64_t generation=[terminal presentFrameForBenchmarkWithScrollDelta:(frames%240)<120?1:-1];if(!TWaitForMetalGeneration(terminal,generation,2)){[window close];fprintf(stderr,"phase5-soak failed stage=frame-timeout frame=%lu\n",(unsigned long)frames);return 130;}if(frames%300==0){NSDictionary *cache=[terminal metalCacheDiagnosticsForRendererSelfTest],*scheduler=[terminal metalSchedulerDiagnosticsForRendererSelfTest];memoryMaximum=MAX(memoryMaximum,TAppFootprintMiB());if([cache[@"imageBytes"] unsignedIntegerValue]>[cache[@"imageBudget"] unsignedIntegerValue]||[scheduler[@"pendingSnapshots"] unsignedIntegerValue]>1||[scheduler[@"maximumInFlightFrames"] unsignedIntegerValue]>1||[scheduler[@"generationReversals"] unsignedIntegerValue]){[window close];fprintf(stderr,"phase5-soak failed stage=bounds cache=%s scheduler=%s\n",cache.description.UTF8String,scheduler.description.UTF8String);return 131;}}frames++;[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];}}
    NSDictionary *cache=[terminal metalCacheDiagnosticsForRendererSelfTest],*scheduler=[terminal metalSchedulerDiagnosticsForRendererSelfTest];double elapsed=CFAbsoluteTimeGetCurrent()-started,memoryEnd=TAppFootprintMiB();memoryMaximum=MAX(memoryMaximum,memoryEnd);BOOL valid=[terminal.diagnosticState[@"renderer"] isEqual:@"metal"]&&[scheduler[@"generationReversals"] unsignedIntegerValue]==0&&[scheduler[@"maximumInFlightFrames"] unsignedIntegerValue]<=1&&[cache[@"imageBytes"] unsignedIntegerValue]<=[cache[@"imageBudget"] unsignedIntegerValue]&&memoryMaximum<=256;[window close];if(!valid){fprintf(stderr,"phase5-soak failed stage=final memory-max-mib=%.1f cache=%s scheduler=%s\n",memoryMaximum,cache.description.UTF8String,scheduler.description.UTF8String);return 132;}fprintf(stdout,"phase5-soak ok seconds=%.1f frames=%lu mib=%.1f memory-start-mib=%.1f memory-max-mib=%.1f memory-end-mib=%.1f memory-limit-mib=256 cache-bytes=%lu max-in-flight=%lu reversals=%lu\n",elapsed,(unsigned long)frames,(double)bytes/1048576.0,memoryStart,memoryMaximum,memoryEnd,(unsigned long)[cache[@"totalCacheBytes"] unsignedIntegerValue],(unsigned long)[scheduler[@"maximumInFlightFrames"] unsignedIntegerValue],(unsigned long)[scheduler[@"generationReversals"] unsignedIntegerValue]);return 0;
}

static void TParityWriteASCII(TCell *cells,NSUInteger rows,NSUInteger columns,NSUInteger row,NSUInteger column,const char *text,uint8_t flags,uint32_t foreground,uint32_t background) {
    if(!cells||row>=rows||!text)return;
    for(NSUInteger index=0;text[index]&&column+index<columns;index++)cells[row*columns+column+index]=(TCell){.ch=(uint8_t)text[index],.flags=flags,.fg=foreground,.bg=background};
}

static CGImageRef TParityCheckerImage(void) {
    const size_t width=36,height=24,bytesPerRow=width*4;
    CGColorSpaceRef colorSpace=CGColorSpaceCreateDeviceRGB();CGContextRef context=colorSpace?CGBitmapContextCreate(NULL,width,height,8,bytesPerRow,colorSpace,(CGBitmapInfo)(kCGImageAlphaPremultipliedFirst|kCGBitmapByteOrder32Little)):NULL;if(colorSpace)CGColorSpaceRelease(colorSpace);
    if(!context)return NULL;
    CGContextSetRGBFillColor(context,0.08,0.16,0.32,1);CGContextFillRect(context,CGRectMake(0,0,width,height));
    CGContextSetRGBFillColor(context,0.95,0.28,0.18,1);CGContextFillRect(context,CGRectMake(0,0,width/2,height/2));
    CGContextSetRGBFillColor(context,0.18,0.82,0.42,1);CGContextFillRect(context,CGRectMake(width/2,height/2,width/2,height/2));
    CGImageRef image=CGBitmapContextCreateImage(context);CGContextRelease(context);return image;
}

static TRenderSnapshot *TParityFixture(TRenderSnapshot *seed,uint64_t generation,NSString *cursorStyle,BOOL cursorFocused,BOOL effects,BOOL tiled,BOOL partialDamage,CGFloat scale) {
    TRenderMetrics metrics=seed.metrics;metrics.scale=MAX(1,scale);NSUInteger rows=metrics.rows,columns=metrics.columns,count=rows*columns;
    NSMutableData *cellData=[NSMutableData dataWithLength:count*sizeof(TCell)],*underlineData=[NSMutableData dataWithLength:count],*selectionData=[NSMutableData dataWithLength:count],*searchData=[NSMutableData dataWithLength:count],*linkData=[NSMutableData dataWithLength:count];
    TCell *cells=cellData.mutableBytes;uint8_t *underlines=underlineData.mutableBytes,*selection=selectionData.mutableBytes,*search=searchData.mutableBytes,*links=linkData.mutableBytes;
    TCell blank={.ch=' ',.flags=0,.fg=TDefaultColor,.bg=TDefaultColor};for(NSUInteger index=0;index<count;index++)cells[index]=blank;for(NSUInteger row=0;row<MIN((NSUInteger)12,rows);row++)for(NSUInteger column=0;column<MIN((NSUInteger)32,columns);column++)cells[row*columns+column]=(TCell){.ch='M',.flags=0,.fg=TDefaultColor,.bg=TDefaultColor};
    TParityWriteASCII(cells,rows,columns,0,0,"ASCII plain 0123456789",0,TDefaultColor,TDefaultColor);
    TParityWriteASCII(cells,rows,columns,1,0,"BOLD",TBold,0xF4D35E,TDefaultColor);TParityWriteASCII(cells,rows,columns,1,6,"ITALIC",TItalic,0x8BE9FD,TDefaultColor);TParityWriteASCII(cells,rows,columns,1,14,"INVERSE",TInverse,0xF8F8F2,0x303040);
    if(rows>2&&columns>15){NSUInteger base=2*columns;cells[base]=(TCell){.ch=0x03BB,.fg=TDefaultColor,.bg=TDefaultColor};cells[base+2]=(TCell){.ch=0x0416,.fg=0xBD93F9,.bg=TDefaultColor};cells[base+4]=(TCell){.ch=0x6F22,.flags=TWide,.fg=TDefaultColor,.bg=TDefaultColor};cells[base+5]=(TCell){.ch=' ',.flags=TContinuation,.fg=TDefaultColor,.bg=TDefaultColor};cells[base+7]=(TCell){.ch=0x1F642,.flags=TWide,.fg=TDefaultColor,.bg=TDefaultColor};cells[base+8]=(TCell){.ch=' ',.flags=TContinuation,.fg=TDefaultColor,.bg=TDefaultColor};cells[base+10]=(TCell){.ch=0xFFFFFFu,.fg=TDefaultColor,.bg=TDefaultColor};}
    NSArray<NSString *> *graphemes=@[@"e\u0301",@"👩🏽‍💻",@"🇦🇺",@"❤️",@"क्ष",@"نّ",@"ก้",@"✈️",@"☹︎"];
    if(rows>3&&columns>=graphemes.count*3){NSUInteger base=3*columns;for(NSUInteger index=0;index<graphemes.count;index++){NSUInteger column=index*3;cells[base+column]=(TCell){.ch=(uint32_t)(TClusterBase+index),.flags=(uint8_t)(TCluster|TWide),.fg=TDefaultColor,.bg=TDefaultColor};cells[base+column+1]=(TCell){.ch=' ',.flags=TContinuation,.fg=TDefaultColor,.bg=TDefaultColor};}}
    if(rows>4){TParityWriteASCII(cells,rows,columns,4,0,"UNDERLINES",TUnderline,0xFF79C6,TDefaultColor);for(NSUInteger index=0;index<MIN((NSUInteger)5,columns);index++)underlines[4*columns+index]=index+1;}
    if(rows>5){TParityWriteASCII(cells,rows,columns,5,0,"SELECTED CELLS",0,TDefaultColor,TDefaultColor);for(NSUInteger index=0;index<MIN((NSUInteger)8,columns);index++)selection[5*columns+index]=1;}
    if(rows>6){TParityWriteASCII(cells,rows,columns,6,0,"SEARCH MATCH",0,TDefaultColor,TDefaultColor);for(NSUInteger index=0;index<MIN((NSUInteger)6,columns);index++)search[6*columns+7+index]=1;}
    NSMutableDictionary<NSNumber *,NSString *> *linkTargets=[NSMutableDictionary dictionary];if(rows>7){TParityWriteASCII(cells,rows,columns,7,0,"HYPERLINK",0,0x50FA7B,TDefaultColor);for(NSUInteger index=0;index<MIN((NSUInteger)9,columns);index++){NSUInteger cell=7*columns+index;links[cell]=1;linkTargets[@(cell)]=@"https://example.invalid/termatica-parity";}}
    if(rows>8){TParityWriteASCII(cells,rows,columns,8,0,"TRUECOLOR",0,0x12D6DF,0x402060);}
    if(rows>11){for(NSUInteger row=10;row<=11;row++)for(NSUInteger column=0;column<MIN((NSUInteger)24,columns);column++)cells[row*columns+column]=(TCell){.ch=' ',.flags=0,.fg=TDefaultColor,.bg=row==10?0x7A2040:0x204E78};TParityWriteASCII(cells,rows,columns,10,1,"COLOUR BLOCK",TBold,0xFFFFFF,0x7A2040);TParityWriteASCII(cells,rows,columns,11,1,"PARITY MARKER",0,0xFFFFFF,0x204E78);}
    if(rows>14&&columns>10){const uint32_t logo[][10]={{0x2590,0x259B,0x2588,0x2588,0x2588,0x259C,0x258C,0,0,0},{0x259D,0x259C,0x2588,0x2588,0x2588,0x2588,0x2588,0x259B,0x2598,0},{' ',' ',0x2598,0x2598,' ',0x259D,0x259D,0,0,0}};for(NSUInteger row=0;row<3;row++)for(NSUInteger column=0;column<10&&logo[row][column];column++)cells[(12+row)*columns+column]=(TCell){.ch=logo[row][column],.fg=0xE58A5B,.bg=TDefaultColor};}
    CGImageRef checker=TParityCheckerImage();NSDictionary *images=@{};if(checker&&rows>9&&columns>20)images=@{@((9u<<16)|18u):CFBridgingRelease(checker)};else if(checker)CGImageRelease(checker);
    NSMutableDictionary *style=[seed.style mutableCopy];style[@"backgroundAlpha"]=@1;style[@"cursorStyle"]=cursorStyle;style[@"cursorFocused"]=@(cursorFocused);style[@"colorize"]=@YES;style[@"glow"]=effects?@0.45:@0;style[@"scanlines"]=effects?@0.8:@0;style[@"scanlineSpacing"]=@4;style[@"scanlineThickness"]=@1;style[@"vignette"]=effects?@0.7:@0;style[@"vignetteLayers"]=@8;style[@"tiled"]=@(tiled);
    NSUInteger cursorX=MIN((NSUInteger)14,columns-1),cursorY=MIN((NSUInteger)10,rows-1);NSRange damaged=partialDamage?NSMakeRange(MIN((NSUInteger)4,rows-1),MIN((NSUInteger)4,rows-MIN((NSUInteger)4,rows-1))):NSMakeRange(0,rows);
    return [[TRenderSnapshot alloc]initWithGeneration:generation metrics:metrics cells:[cellData copy] cellRows:nil underlineStyles:[underlineData copy] selectionMask:[selectionData copy] searchMask:[searchData copy] linkMask:[linkData copy] graphemes:graphemes style:[style copy] links:linkTargets images:images cursorX:cursorX cursorY:cursorY cursorVisible:YES historyCount:240 historyOffset:80 fullDamage:!partialDamage damagedRows:damaged];
}

static BOOL TValidateParityFixture(NSString *name,TRenderSnapshot *snapshot,NSString **failure) {
    if(!snapshot.isValid){if(failure)*failure=[NSString stringWithFormat:@"%@ invalid snapshot",name];return NO;}
    NSUInteger count=snapshot.metrics.rows*snapshot.metrics.columns;const TCell *cells=snapshot.cells.bytes;const uint8_t *underlines=snapshot.underlineStyles.bytes,*selection=snapshot.selectionMask.bytes,*search=snapshot.searchMask.bytes,*links=snapshot.linkMask.bytes;NSUInteger bold=0,italic=0,inverse=0,wide=0,continuation=0,cluster=0,blocks=0,selected=0,searched=0,linked=0;BOOL underlineStyles[6]={0};
    for(NSUInteger index=0;index<count;index++){uint8_t flags=cells[index].flags;TBlockElementRect blockRects[2];bold+=(flags&TBold)!=0;italic+=(flags&TItalic)!=0;inverse+=(flags&TInverse)!=0;wide+=(flags&TWide)!=0;continuation+=(flags&TContinuation)!=0;cluster+=(flags&TCluster)!=0;blocks+=TBlockElementRects(cells[index].ch,blockRects)>0;selected+=selection[index]!=0;searched+=search[index]!=0;linked+=links[index]!=0;if(underlines[index]<=5)underlineStyles[underlines[index]]=YES;}
    BOOL allUnderlines=YES;for(NSUInteger index=1;index<=5;index++)allUnderlines&=underlineStyles[index];
    BOOL scriptCorpus=[snapshot.graphemes containsObject:@"क्ष"]&&[snapshot.graphemes containsObject:@"نّ"]&&[snapshot.graphemes containsObject:@"ก้"]&&[snapshot.graphemes containsObject:@"✈️"]&&[snapshot.graphemes containsObject:@"☹︎"];
    BOOL complete=bold&&italic&&inverse&&wide&&continuation&&cluster>=9&&blocks>=10&&selected&&searched&&linked&&allUnderlines&&snapshot.graphemes.count>=9&&scriptCorpus&&snapshot.images.count&&snapshot.links.count&&snapshot.cursorVisible&&snapshot.historyCount&&snapshot.historyOffset>0;
    if(!complete&&failure)*failure=[NSString stringWithFormat:@"%@ incomplete corpus bold=%lu italic=%lu inverse=%lu wide=%lu continuation=%lu cluster=%lu selection=%lu search=%lu links=%lu underlines=%d graphemes=%lu images=%lu",name,(unsigned long)bold,(unsigned long)italic,(unsigned long)inverse,(unsigned long)wide,(unsigned long)continuation,(unsigned long)cluster,(unsigned long)selected,(unsigned long)searched,(unsigned long)linked,allUnderlines,(unsigned long)snapshot.graphemes.count,(unsigned long)snapshot.images.count];
    return complete;
}

static TRenderSnapshot *TParityContractVariant(TRenderSnapshot *source,TRenderMetrics metrics,NSData *cells,NSData *selection,NSUInteger cursorX,NSRange damagedRows) {
    return [[TRenderSnapshot alloc]initWithGeneration:source.generation metrics:metrics cells:cells?:source.cells cellRows:nil underlineStyles:source.underlineStyles selectionMask:selection?:source.selectionMask searchMask:source.searchMask linkMask:source.linkMask graphemes:source.graphemes style:source.style links:source.links images:source.images cursorX:cursorX cursorY:source.cursorY cursorVisible:source.cursorVisible historyCount:source.historyCount historyOffset:source.historyOffset fullDamage:source.fullDamage damagedRows:damagedRows];
}

static BOOL TValidateParityContractRejections(TRenderSnapshot *valid,NSString **failure) {
    TRenderMetrics emptyMetrics=valid.metrics;emptyMetrics.rows=0;NSArray<NSDictionary *> *invalid=@[
        @{@"name":@"zero-rows",@"snapshot":TParityContractVariant(valid,emptyMetrics,nil,nil,valid.cursorX,valid.damagedRows)},
        @{@"name":@"short-cells",@"snapshot":TParityContractVariant(valid,valid.metrics,NSData.data,nil,valid.cursorX,valid.damagedRows)},
        @{@"name":@"short-selection",@"snapshot":TParityContractVariant(valid,valid.metrics,nil,NSData.data,valid.cursorX,valid.damagedRows)},
        @{@"name":@"cursor-out-of-range",@"snapshot":TParityContractVariant(valid,valid.metrics,nil,nil,valid.metrics.columns,valid.damagedRows)},
        @{@"name":@"damage-out-of-range",@"snapshot":TParityContractVariant(valid,valid.metrics,nil,nil,valid.cursorX,NSMakeRange(valid.metrics.rows,1))}
    ];
    for(NSDictionary *item in invalid)if([item[@"snapshot"] isValid]){if(failure)*failure=[NSString stringWithFormat:@"invalid snapshot accepted: %@",item[@"name"]];return NO;}return YES;
}

static NSDictionary *TCaptureAppKitParityFrame(TTerminalView *view,TRenderSnapshot *snapshot) {
    NSUInteger width=(NSUInteger)ceil(snapshot.metrics.viewportWidth*snapshot.metrics.scale),height=(NSUInteger)ceil(snapshot.metrics.viewportHeight*snapshot.metrics.scale),bytesPerRow=width*4;if(!width||!height)return @{};
    CGFloat sourceScale=MAX((CGFloat)2,snapshot.metrics.scale);NSUInteger sourceWidth=(NSUInteger)ceil(snapshot.metrics.viewportWidth*sourceScale),sourceHeight=(NSUInteger)ceil(snapshot.metrics.viewportHeight*sourceScale),sourceStride=sourceWidth*4;NSMutableData *sourcePixels=[NSMutableData dataWithLength:sourceStride*sourceHeight];CGColorSpaceRef colorSpace=CGColorSpaceCreateDeviceRGB();CGContextRef source=colorSpace?CGBitmapContextCreate(sourcePixels.mutableBytes,sourceWidth,sourceHeight,8,sourceStride,colorSpace,(CGBitmapInfo)(kCGImageAlphaPremultipliedFirst|kCGBitmapByteOrder32Little)):NULL;if(colorSpace)CGColorSpaceRelease(colorSpace);if(!source)return @{};
    CGContextScaleCTM(source,sourceScale,sourceScale);NSGraphicsContext *context=[NSGraphicsContext graphicsContextWithCGContext:source flipped:YES];[view setDisplaySnapshotForRendererSelfTest:snapshot];[NSGraphicsContext saveGraphicsState];NSGraphicsContext.currentContext=context;[view drawRect:view.bounds];[NSGraphicsContext restoreGraphicsState];CGContextFlush(source);CGContextRelease(source);
    NSMutableData *pixels=[NSMutableData dataWithLength:bytesPerRow*height];const uint8_t *sourceBytes=sourcePixels.bytes;uint8_t *targetBytes=pixels.mutableBytes;for(NSUInteger y=0;y<height;y++){NSUInteger sy0=y*sourceHeight/height,sy1=MAX(sy0+1,(y+1)*sourceHeight/height);for(NSUInteger x=0;x<width;x++){NSUInteger sx0=x*sourceWidth/width,sx1=MAX(sx0+1,(x+1)*sourceWidth/width);uint64_t totals[4]={0};NSUInteger samples=0;for(NSUInteger sy=sy0;sy<sy1;sy++){const uint8_t *row=sourceBytes+sy*sourceStride;for(NSUInteger sx=sx0;sx<sx1;sx++){for(NSUInteger channel=0;channel<4;channel++)totals[channel]+=row[sx*4+channel];samples++;}}for(NSUInteger channel=0;channel<4;channel++)targetBytes[y*bytesPerRow+x*4+channel]=(uint8_t)(totals[channel]/MAX((NSUInteger)1,samples));}}
    return @{@"pixels":[pixels copy],@"width":@(width),@"height":@(height),@"bytesPerRow":@(bytesPerRow),@"generation":@(snapshot.generation)};
}

static TRenderSnapshot *TTransparentRedrawSnapshot(TRenderSnapshot *source,uint64_t generation,NSString *text,CGFloat alpha,CGFloat glow) {
    NSUInteger rows=source.metrics.rows,columns=source.metrics.columns,count=rows*columns;NSMutableData *cells=[NSMutableData dataWithLength:count*sizeof(TCell)],*underlines=[NSMutableData dataWithLength:count],*selection=[NSMutableData dataWithLength:count],*search=[NSMutableData dataWithLength:count],*links=[NSMutableData dataWithLength:count];TCell *values=cells.mutableBytes,blank={.ch=' ',.fg=TDefaultColor,.bg=TDefaultColor};for(NSUInteger index=0;index<count;index++)values[index]=blank;NSData *utf8=[text dataUsingEncoding:NSUTF8StringEncoding];const uint8_t *bytes=utf8.bytes;for(NSUInteger index=0;index<MIN(columns,utf8.length);index++)values[index]=(TCell){.ch=bytes[index],.fg=TDefaultColor,.bg=TDefaultColor};NSMutableDictionary *style=[source.style mutableCopy];style[@"backgroundAlpha"]=@(alpha);style[@"glow"]=@(glow);style[@"scanlines"]=@0;style[@"vignette"]=@0;return [[TRenderSnapshot alloc]initWithGeneration:generation metrics:source.metrics cells:cells cellRows:nil underlineStyles:underlines selectionMask:selection searchMask:search linkMask:links graphemes:@[] style:style links:@{} images:@{} cursorX:MIN(text.length,columns-1) cursorY:0 cursorVisible:NO historyCount:0 historyOffset:0 fullDamage:YES damagedRows:NSMakeRange(0,rows)];
}

static BOOL TAppKitTransparentRedrawMatchesClean(TTerminalView *view,TRenderSnapshot *source) {
    NSUInteger width=(NSUInteger)ceil(source.metrics.viewportWidth),height=(NSUInteger)ceil(source.metrics.viewportHeight),stride=width*4;if(!width||!height)return NO;NSArray<NSString *> *updates=@[@"Codex streaming response with a long redraw tail",@"OK",@"status: checking renderer state",@"",@"prompt >",@"a much longer line that must replace every prior glyph",@"done"];
    for(NSNumber *glow in @[@0,@0.06]){
      for(NSNumber *alphaValue in @[@0,@0.28]){CGFloat alpha=alphaValue.doubleValue;NSMutableData *incremental=[NSMutableData dataWithLength:stride*height],*clean=[NSMutableData dataWithLength:stride*height];CGColorSpaceRef colorSpace=CGColorSpaceCreateDeviceRGB();CGContextRef incrementalContext=colorSpace?CGBitmapContextCreate(incremental.mutableBytes,width,height,8,stride,colorSpace,(CGBitmapInfo)(kCGImageAlphaPremultipliedFirst|kCGBitmapByteOrder32Little)):NULL;CGContextRef cleanContext=colorSpace?CGBitmapContextCreate(clean.mutableBytes,width,height,8,stride,colorSpace,(CGBitmapInfo)(kCGImageAlphaPremultipliedFirst|kCGBitmapByteOrder32Little)):NULL;if(colorSpace)CGColorSpaceRelease(colorSpace);if(!incrementalContext||!cleanContext){if(incrementalContext)CGContextRelease(incrementalContext);if(cleanContext)CGContextRelease(cleanContext);return NO;}NSGraphicsContext *graphics=[NSGraphicsContext graphicsContextWithCGContext:incrementalContext flipped:YES];[NSGraphicsContext saveGraphicsState];NSGraphicsContext.currentContext=graphics;TRenderSnapshot *finalFrame=nil;for(NSUInteger cycle=0;cycle<28;cycle++){NSString *text=updates[cycle%updates.count];if(glow.doubleValue>0)text=cycle%2?@"abcdefghijklXnopqrstuvwxyz":@"abcdefghijklmnopqrstuvwxyz";
        finalFrame=TTransparentRedrawSnapshot(source,9001+cycle,text,alpha,glow.doubleValue);[view setDisplaySnapshotForRendererSelfTest:finalFrame];CGFloat top=[finalFrame.style[@"top"] doubleValue];NSRect damage=cycle?NSMakeRect(0,top,view.bounds.size.width,finalFrame.metrics.cellHeight):view.bounds;
        if(cycle&&glow.doubleValue>0){
            CGFloat w=finalFrame.metrics.cellWidth;
            damage.origin.x=[finalFrame.style[@"left"] doubleValue]+10*w;
            damage.size.width=5*w;
        }
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(damage);
        [view drawRect:damage];
        [NSGraphicsContext restoreGraphicsState];}[NSGraphicsContext restoreGraphicsState];CGContextFlush(incrementalContext);graphics=[NSGraphicsContext graphicsContextWithCGContext:cleanContext flipped:YES];[NSGraphicsContext saveGraphicsState];NSGraphicsContext.currentContext=graphics;[view setDisplaySnapshotForRendererSelfTest:finalFrame];[view drawRect:view.bounds];[NSGraphicsContext restoreGraphicsState];CGContextFlush(cleanContext);CGContextRelease(incrementalContext);CGContextRelease(cleanContext);if(![incremental isEqual:clean])return NO;
      }
    }
    return YES;
}

static double TParityBlockRMS(NSDictionary *appkit,NSDictionary *metal,TRenderSnapshot *snapshot,BOOL flipAppKit) {
    NSData *a=appkit[@"pixels"],*b=metal[@"pixels"];NSUInteger width=[metal[@"width"] unsignedIntegerValue],height=[metal[@"height"] unsignedIntegerValue],aWidth=[appkit[@"width"] unsignedIntegerValue],aHeight=[appkit[@"height"] unsignedIntegerValue],aStride=[appkit[@"bytesPerRow"] unsignedIntegerValue],bStride=[metal[@"bytesPerRow"] unsignedIntegerValue];if(!a.length||!b.length||width!=aWidth||height!=aHeight||!aStride||!bStride)return DBL_MAX;
    CGFloat scale=snapshot.metrics.scale,left=[snapshot.style[@"left"] doubleValue],top=[snapshot.style[@"top"] doubleValue];NSUInteger contentWidth=MIN(width,(NSUInteger)ceil((left+MIN((NSUInteger)32,snapshot.metrics.columns)*snapshot.metrics.cellWidth)*scale)),contentHeight=MIN(height,(NSUInteger)ceil((top+MIN((NSUInteger)12,snapshot.metrics.rows)*snapshot.metrics.cellHeight)*scale));if(!contentWidth||!contentHeight)return DBL_MAX;
    const uint8_t *ap=a.bytes,*bp=b.bytes;NSUInteger gridX=MIN((NSUInteger)40,contentWidth),gridY=MIN((NSUInteger)24,contentHeight);double squared=0;NSUInteger samples=0;
    for(NSUInteger gy=0;gy<gridY;gy++)for(NSUInteger gx=0;gx<gridX;gx++){NSUInteger x0=gx*contentWidth/gridX,x1=MAX(x0+1,(gx+1)*contentWidth/gridX),y0=gy*contentHeight/gridY,y1=MAX(y0+1,(gy+1)*contentHeight/gridY);double av[3]={0},bv[3]={0};NSUInteger pixels=0;for(NSUInteger y=y0;y<y1;y+=2){NSUInteger ay=flipAppKit?height-1-y:y;const uint8_t *arow=ap+ay*aStride,*brow=bp+y*bStride;for(NSUInteger x=x0;x<x1;x+=2){for(NSUInteger channel=0;channel<3;channel++){av[channel]+=arow[x*4+channel];bv[channel]+=brow[x*4+channel];}pixels++;}}if(!pixels)continue;for(NSUInteger channel=0;channel<3;channel++){double delta=(av[channel]-bv[channel])/(pixels*255.0);squared+=delta*delta;samples++;}}
    return samples?sqrt(squared/samples):DBL_MAX;
}

static NSDictionary *TParityCellVerticalFlipFrame(NSDictionary *frame,TRenderSnapshot *snapshot) {
    NSData *source=frame[@"pixels"];NSUInteger width=[frame[@"width"] unsignedIntegerValue],height=[frame[@"height"] unsignedIntegerValue],stride=[frame[@"bytesPerRow"] unsignedIntegerValue];if(!source.length||!width||!height||stride<width*4)return @{};NSMutableData *pixels=[source mutableCopy];const uint8_t *input=source.bytes;uint8_t *output=pixels.mutableBytes;CGFloat scale=snapshot.metrics.scale,left=[snapshot.style[@"left"] doubleValue]*scale,top=[snapshot.style[@"top"] doubleValue]*scale,cellHeight=snapshot.metrics.cellHeight*scale;NSUInteger x0=MIN(width,(NSUInteger)floor(MAX(0,left))),x1=MIN(width,(NSUInteger)ceil(MAX(0,left+snapshot.metrics.columns*snapshot.metrics.cellWidth*scale)));for(NSUInteger row=0;row<snapshot.metrics.rows;row++){NSUInteger y0=MIN(height,(NSUInteger)floor(MAX(0,top+row*cellHeight))),y1=MIN(height,(NSUInteger)ceil(MAX(0,top+(row+1)*cellHeight)));if(y1<=y0)continue;for(NSUInteger y=y0;y<y1;y++){NSUInteger sourceY=y0+y1-1-y;memcpy(output+y*stride+x0*4,input+sourceY*stride+x0*4,(x1-x0)*4);}}return @{@"pixels":[pixels copy],@"width":@(width),@"height":@(height),@"bytesPerRow":@(stride),@"generation":frame[@"generation"]?:@0};
}

static NSDictionary *TParityBackgroundOnlyFrame(NSDictionary *frame,TRenderSnapshot *snapshot) {
    NSUInteger width=[frame[@"width"] unsignedIntegerValue],height=[frame[@"height"] unsignedIntegerValue],bytesPerRow=[frame[@"bytesPerRow"] unsignedIntegerValue];if(!width||!height||bytesPerRow<width*4)return @{};NSMutableData *pixels=[NSMutableData dataWithLength:bytesPerRow*height];uint8_t *bytes=pixels.mutableBytes;uint32_t rgb=[snapshot.style[@"background"] unsignedIntValue];uint8_t red=(rgb>>16)&255,green=(rgb>>8)&255,blue=rgb&255,alpha=(uint8_t)lrint(MAX(0,MIN(1,[snapshot.style[@"backgroundAlpha"] doubleValue]))*255.0);for(NSUInteger y=0;y<height;y++){uint8_t *row=bytes+y*bytesPerRow;for(NSUInteger x=0;x<width;x++){row[x*4]=blue;row[x*4+1]=green;row[x*4+2]=red;row[x*4+3]=alpha;}}return @{@"pixels":[pixels copy],@"width":@(width),@"height":@(height),@"bytesPerRow":@(bytesPerRow),@"generation":frame[@"generation"]?:@0};
}

static void TWriteParityPPM(NSDictionary *frame,NSString *path) {
    NSData *pixels=frame[@"pixels"];NSUInteger width=[frame[@"width"] unsignedIntegerValue],height=[frame[@"height"] unsignedIntegerValue],stride=[frame[@"bytesPerRow"] unsignedIntegerValue];if(!pixels.length||!width||!height||stride<width*4||!path.length)return;
    NSMutableData *ppm=[NSMutableData data];NSData *header=[[NSString stringWithFormat:@"P6\n%lu %lu\n255\n",(unsigned long)width,(unsigned long)height] dataUsingEncoding:NSASCIIStringEncoding];[ppm appendData:header];const uint8_t *source=pixels.bytes;NSMutableData *row=[NSMutableData dataWithLength:width*3];uint8_t *rgb=row.mutableBytes;for(NSUInteger y=0;y<height;y++){const uint8_t *bgra=source+y*stride;for(NSUInteger x=0;x<width;x++){rgb[x*3]=bgra[x*4+2];rgb[x*3+1]=bgra[x*4+1];rgb[x*3+2]=bgra[x*4];}[ppm appendData:row];}[ppm writeToFile:path atomically:YES];
}

static NSArray<NSDictionary *> *TParityCorpus(TRenderSnapshot *seed) {
    return @[
        @{@"name":@"text-styles-unicode-1x",@"snapshot":TParityFixture(seed,1001,@"block",YES,NO,NO,NO,1)},
        @{@"name":@"text-styles-unicode-2x",@"snapshot":TParityFixture(seed,1002,@"block",YES,NO,NO,NO,2)},
        @{@"name":@"cursor-bar",@"snapshot":TParityFixture(seed,1003,@"bar",YES,NO,NO,NO,seed.metrics.scale)},
        @{@"name":@"cursor-underline-inactive",@"snapshot":TParityFixture(seed,1004,@"underline",NO,NO,NO,NO,seed.metrics.scale)},
        @{@"name":@"effects",@"snapshot":TParityFixture(seed,1005,@"block",YES,YES,NO,NO,seed.metrics.scale)},
        @{@"name":@"tiled-effects",@"snapshot":TParityFixture(seed,1006,@"block",YES,YES,YES,NO,seed.metrics.scale)},
        @{@"name":@"partial-damage-history-image",@"snapshot":TParityFixture(seed,1007,@"block",YES,NO,NO,YES,seed.metrics.scale)}
    ];
}

static int TRunRendererParityCorpus(void) {
    if(getenv("CI")){
        TConfig *headlessConfig=[TConfig new];headlessConfig.renderer=@"appkit";headlessConfig.shell=@"/usr/bin/true";headlessConfig.shellArguments=@[];TTerminalView *headless=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,720,440) config:headlessConfig];NSArray<NSDictionary *> *fixtures=TParityCorpus(headless.renderSnapshot);
        for(NSDictionary *fixture in fixtures){NSString *failure=nil;if(!TValidateParityFixture(fixture[@"name"],fixture[@"snapshot"],&failure)){fprintf(stderr,"renderer-parity-self-test failed stage=headless-semantic fixture=%s reason=%s\n",[fixture[@"name"] UTF8String],failure.UTF8String);return 70;}}
        NSString *contractFailure=nil;if(!TValidateParityContractRejections(fixtures.firstObject[@"snapshot"],&contractFailure)){fprintf(stderr,"renderer-parity-self-test failed stage=headless-contract reason=%s\n",contractFailure.UTF8String);return 76;}
        fprintf(stdout,"renderer-parity-self-test ok mode=headless-ci semantic=exact malformed=rejected fixtures=%lu pixel-gate=requires-metal-host\n",(unsigned long)fixtures.count);return 0;
    }
    setenv("TERMATICA_METAL_VALIDATE_PIXELS","1",1);TConfig *appkitConfig=[TConfig new],*metalConfig=[TConfig new];appkitConfig.renderer=@"appkit";metalConfig.renderer=@"metal";appkitConfig.blur=metalConfig.blur=NO;appkitConfig.shell=metalConfig.shell=@"/usr/bin/true";appkitConfig.shellArguments=metalConfig.shellArguments=@[];
    NSRect frame=NSMakeRect(0,0,720,440);NSWindow *appkitWindow=[[NSWindow alloc]initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO],*metalWindow=[[NSWindow alloc]initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];appkitWindow.releasedWhenClosed=metalWindow.releasedWhenClosed=NO;TTerminalView *appkit=[[TTerminalView alloc]initWithFrame:appkitWindow.contentView.bounds config:appkitConfig],*metal=[[TTerminalView alloc]initWithFrame:metalWindow.contentView.bounds config:metalConfig];appkit.activeTerminal=metal.activeTerminal=YES;appkitWindow.contentView=appkit;metalWindow.contentView=metal;[appkitWindow orderFront:nil];[metalWindow orderFront:nil];[appkitWindow displayIfNeeded];[metalWindow displayIfNeeded];NSDate *ready=[NSDate dateWithTimeIntervalSinceNow:0.05];while(ready.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:ready];unsetenv("TERMATICA_METAL_VALIDATE_PIXELS");
    TRenderSnapshot *seed=appkit.renderSnapshot;NSArray<NSDictionary *> *fixtures=TParityCorpus(seed);
    if(!TAppKitTransparentRedrawMatchesClean(appkit,seed)){[appkitWindow close];[metalWindow close];fputs("renderer-parity-self-test failed stage=transparent-incremental-redraw\n",stderr);return 81;}
    for(NSDictionary *fixture in fixtures){NSString *failure=nil;if(!TValidateParityFixture(fixture[@"name"],fixture[@"snapshot"],&failure)){fprintf(stderr,"renderer-parity-self-test failed stage=semantic fixture=%s reason=%s\n",[fixture[@"name"] UTF8String],failure.UTF8String);[appkitWindow close];[metalWindow close];return 70;}}
    NSString *contractFailure=nil;if(!TValidateParityContractRejections(fixtures.firstObject[@"snapshot"],&contractFailure)){fprintf(stderr,"renderer-parity-self-test failed stage=contract reason=%s\n",contractFailure.UTF8String);[appkitWindow close];[metalWindow close];return 76;}
    if(![metal.diagnosticState[@"renderer"] isEqual:@"metal"]){[appkitWindow close];[metalWindow close];fprintf(stdout,"renderer-parity-self-test ok semantic-only metal=unavailable fixtures=%lu\n",(unsigned long)fixtures.count);return 0;}
    double worst=0,backgroundOnlyRMS=0;NSMutableDictionary<NSNumber *,NSNumber *> *orientations=[NSMutableDictionary dictionary];
    for(NSDictionary *fixture in fixtures){
        NSString *name=fixture[@"name"];TRenderSnapshot *snapshot=fixture[@"snapshot"];
        if(![appkit configureRendererForSnapshotSelfTest:snapshot]||![metal configureRendererForSnapshotSelfTest:snapshot]){fprintf(stderr,"renderer-parity-self-test failed stage=configure fixture=%s scale=%.1f\n",name.UTF8String,snapshot.metrics.scale);[appkitWindow close];[metalWindow close];return 75;}
        NSDictionary *appkitFrame=TCaptureAppKitParityFrame(appkit,snapshot);[metal presentSnapshotForRendererSelfTest:snapshot];NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:3];
        while([metal.diagnosticState[@"renderGeneration"] unsignedLongLongValue]<snapshot.generation&&deadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
        NSDictionary *metalFrame=[metal metalFrameCaptureForRendererSelfTest];
        NSString *dumpDirectory=[NSProcessInfo.processInfo.environment objectForKey:@"TERMATICA_PARITY_DUMP_DIR"];if(dumpDirectory.length){NSString *safeName=[name stringByReplacingOccurrencesOfString:@"/" withString:@"-"];TWriteParityPPM(appkitFrame,[dumpDirectory stringByAppendingPathComponent:[safeName stringByAppendingString:@"-appkit.ppm"]]);TWriteParityPPM(metalFrame,[dumpDirectory stringByAppendingPathComponent:[safeName stringByAppendingString:@"-metal.ppm"]]);}
        if([metalFrame[@"generation"] unsignedLongLongValue]<snapshot.generation){fprintf(stderr,"renderer-parity-self-test failed stage=metal-timeout fixture=%s expected=%llu actual=%llu\n",name.UTF8String,(unsigned long long)snapshot.generation,(unsigned long long)[metalFrame[@"generation"] unsignedLongLongValue]);[appkitWindow close];[metalWindow close];return 71;}
        if([metalFrame[@"colorGlyphs"] unsignedIntegerValue]<3){fprintf(stderr,"renderer-parity-self-test failed stage=color-glyph-path fixture=%s color-glyphs=%lu required=3\n",name.UTF8String,(unsigned long)[metalFrame[@"colorGlyphs"] unsignedIntegerValue]);[appkitWindow close];[metalWindow close];return 77;}
        if([metalFrame[@"fallbackGlyphs"] unsignedIntegerValue]<1){fprintf(stderr,"renderer-parity-self-test failed stage=fallback-glyph-path fixture=%s fallback-glyphs=%lu required=1\n",name.UTF8String,(unsigned long)[metalFrame[@"fallbackGlyphs"] unsignedIntegerValue]);[appkitWindow close];[metalWindow close];return 78;}
        double direct=TParityBlockRMS(appkitFrame,metalFrame,snapshot,NO),flipped=TParityBlockRMS(appkitFrame,metalFrame,snapshot,YES);BOOL useFlip=flipped<direct;double rms=MIN(direct,flipped),cellFlippedRMS=TParityBlockRMS(appkitFrame,TParityCellVerticalFlipFrame(metalFrame,snapshot),snapshot,useFlip);NSNumber *scaleKey=@(snapshot.metrics.scale),*knownOrientation=orientations[scaleKey];
        if(!knownOrientation)orientations[scaleKey]=@(useFlip);else if(knownOrientation.boolValue!=useFlip){fprintf(stderr,"renderer-parity-self-test failed stage=capture-orientation fixture=%s scale=%.1f direct=%.4f flipped=%.4f\n",name.UTF8String,snapshot.metrics.scale,direct,flipped);[appkitWindow close];[metalWindow close];return 72;}
        if([fixture isEqual:fixtures.firstObject])backgroundOnlyRMS=TParityBlockRMS(appkitFrame,TParityBackgroundOnlyFrame(metalFrame,snapshot),snapshot,useFlip);
        if(!isfinite(rms)||rms>0.22){fprintf(stderr,"renderer-parity-self-test failed stage=visual fixture=%s rms=%.4f limit=0.2200 direct=%.4f flipped=%.4f negative=%.4f\n",name.UTF8String,rms,direct,flipped,backgroundOnlyRMS);[appkitWindow close];[metalWindow close];return 73;}
        if(![name containsString:@"effects"]&&rms>0.12){fprintf(stderr,"renderer-parity-self-test failed stage=glyph-fidelity fixture=%s rms=%.4f limit=0.1200\n",name.UTF8String,rms);[appkitWindow close];[metalWindow close];return 80;}
        if(!isfinite(cellFlippedRMS)||cellFlippedRMS<=rms+0.005){fprintf(stderr,"renderer-parity-self-test failed stage=glyph-orientation fixture=%s normal=%.4f cell-flipped=%.4f required-margin=0.0050\n",name.UTF8String,rms,cellFlippedRMS);[appkitWindow close];[metalWindow close];return 79;}
        worst=MAX(worst,rms);fprintf(stdout,"renderer-parity fixture=%s scale=%.1f rms=%.4f cell-flipped=%.4f orientation=%s color-glyphs=%lu fallback-glyphs=%lu\n",name.UTF8String,snapshot.metrics.scale,rms,cellFlippedRMS,useFlip?"normalized-flipped":"direct",(unsigned long)[metalFrame[@"colorGlyphs"] unsignedIntegerValue],(unsigned long)[metalFrame[@"fallbackGlyphs"] unsignedIntegerValue]);
    }
    if(!isfinite(backgroundOnlyRMS)||backgroundOnlyRMS<=0.22){fprintf(stderr,"renderer-parity-self-test failed stage=negative-control background-only-rms=%.4f required-above=0.2200\n",backgroundOnlyRMS);[appkitWindow close];[metalWindow close];return 74;}
    [appkitWindow close];[metalWindow close];fprintf(stdout,"renderer-parity-self-test ok fixtures=%lu semantic=exact visual-rms-max=%.4f limit=0.2200 negative-control=%.4f\n",(unsigned long)fixtures.count,worst,backgroundOnlyRMS);return 0;
}

static CGImageRef TCreateCacheFixtureImage(NSUInteger index) {
    const size_t width=512,height=512,bytesPerRow=width*4;CGColorSpaceRef colorSpace=CGColorSpaceCreateDeviceRGB();CGContextRef context=colorSpace?CGBitmapContextCreate(NULL,width,height,8,bytesPerRow,colorSpace,(CGBitmapInfo)(kCGImageAlphaPremultipliedFirst|kCGBitmapByteOrder32Little)):NULL;if(colorSpace)CGColorSpaceRelease(colorSpace);if(!context)return NULL;CGFloat red=((index*53)%251)/250.0,green=((index*97)%241)/240.0,blue=((index*149)%239)/238.0;CGContextSetRGBFillColor(context,red,green,blue,1);CGContextFillRect(context,CGRectMake(0,0,width,height));CGContextSetRGBFillColor(context,1-red,1-green,1-blue,1);CGContextFillRect(context,CGRectMake(index%64,index%48,128,96));CGImageRef image=CGBitmapContextCreateImage(context);CGContextRelease(context);return image;
}

static TRenderSnapshot *TCacheFixtureSnapshot(TRenderSnapshot *source,uint64_t generation,NSDictionary *images) {
    return [[TRenderSnapshot alloc]initWithGeneration:generation metrics:source.metrics cells:source.cells cellRows:nil underlineStyles:source.underlineStyles selectionMask:source.selectionMask searchMask:source.searchMask linkMask:source.linkMask graphemes:source.graphemes style:source.style links:source.links images:images cursorX:source.cursorX cursorY:source.cursorY cursorVisible:source.cursorVisible historyCount:source.historyCount historyOffset:source.historyOffset fullDamage:YES damagedRows:NSMakeRange(0,source.metrics.rows)];
}

static TRenderSnapshot *TDenseGlyphCacheSnapshot(TRenderSnapshot *source,uint64_t generation) {
    NSUInteger count=source.metrics.rows*source.metrics.columns,denseCount=MIN(count,(NSUInteger)1200);NSMutableData *cells=[NSMutableData dataWithLength:count*sizeof(TCell)],*underlines=[NSMutableData dataWithLength:count],*selection=[NSMutableData dataWithLength:count],*search=[NSMutableData dataWithLength:count],*links=[NSMutableData dataWithLength:count];TCell *values=cells.mutableBytes;TCell blank={.ch=' ',.fg=TDefaultColor,.bg=TDefaultColor};for(NSUInteger index=0;index<count;index++)values[index]=blank;for(NSUInteger index=0;index<denseCount;index++){uint32_t scalar=(uint32_t)(0x0100+(index%0xC000));if(scalar>=0xD800&&scalar<=0xDFFF)scalar+=0x800;values[index]=(TCell){.ch=scalar,.fg=TDefaultColor,.bg=TDefaultColor};}return [[TRenderSnapshot alloc]initWithGeneration:generation metrics:source.metrics cells:cells cellRows:nil underlineStyles:underlines selectionMask:selection searchMask:search linkMask:links graphemes:@[] style:source.style links:@{} images:@{} cursorX:0 cursorY:0 cursorVisible:NO historyCount:0 historyOffset:0 fullDamage:YES damagedRows:NSMakeRange(0,source.metrics.rows)];
}

static BOOL TWaitForMetalGeneration(TTerminalView *terminal,uint64_t generation,NSTimeInterval seconds) {
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:seconds];while([terminal.diagnosticState[@"renderGeneration"] unsignedLongLongValue]<generation&&deadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];return [terminal.diagnosticState[@"renderGeneration"] unsignedLongLongValue]>=generation;
}

static int TRunRendererCacheSelfTest(void) {
    if(getenv("CI")){TConfig *headlessConfig=[TConfig new];headlessConfig.renderer=@"appkit";headlessConfig.shell=@"/usr/bin/true";headlessConfig.shellArguments=@[];TTerminalView *headless=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,720,440) config:headlessConfig];TRenderSnapshot *base=TParityFixture(headless.renderSnapshot,2001,@"block",YES,NO,NO,NO,2),*dense=TDenseGlyphCacheSnapshot(base,2002);if(!base.isValid||!dense.isValid){fputs("renderer-cache-self-test failed stage=headless-snapshots\n",stderr);return 80;}fputs("renderer-cache-self-test ok mode=headless-ci semantic=exact gpu-cache-gate=requires-metal-host\n",stdout);return 0;}
    [TApplication sharedApplication];TConfig *config=[TConfig new];config.renderer=@"metal";config.blur=NO;config.shell=@"/usr/bin/true";config.shellArguments=@[];NSRect frame=NSMakeRect(0,0,720,440);NSWindow *window=[[NSWindow alloc]initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];window.releasedWhenClosed=NO;TTerminalView *terminal=[[TTerminalView alloc]initWithFrame:window.contentView.bounds config:config];terminal.activeTerminal=YES;window.contentView=terminal;[window orderFront:nil];[window displayIfNeeded];if(![terminal.diagnosticState[@"renderer"] isEqual:@"metal"]){[window close];fputs("renderer-cache-self-test ok metal=unavailable semantic-only\n",stdout);return 0;}
    TRenderSnapshot *base=TParityFixture(terminal.renderSnapshot,2001,@"block",YES,NO,NO,NO,2);if(![terminal configureRendererForSnapshotSelfTest:base]){[window close];fputs("renderer-cache-self-test failed stage=configure\n",stderr);return 80;}[terminal presentSnapshotForRendererSelfTest:base];if(!TWaitForMetalGeneration(terminal,base.generation,3)){[window close];fputs("renderer-cache-self-test failed stage=base-timeout\n",stderr);return 81;}NSDictionary *baseStats=[terminal metalCacheDiagnosticsForRendererSelfTest];if(![baseStats[@"colorAtlasAllocated"] boolValue]||![baseStats[@"glyphEntries"] unsignedIntegerValue]||[baseStats[@"imageEntries"] unsignedIntegerValue]!=1){[window close];fprintf(stderr,"renderer-cache-self-test failed stage=lazy-base stats=%s\n",baseStats.description.UTF8String);return 82;}
    TRenderSnapshot *dense=TDenseGlyphCacheSnapshot(base,2002);[terminal presentSnapshotForRendererSelfTest:dense];if(!TWaitForMetalGeneration(terminal,dense.generation,20)){NSDictionary *state=terminal.diagnosticState,*cache=[terminal metalCacheDiagnosticsForRendererSelfTest];[window close];fprintf(stderr,"renderer-cache-self-test failed stage=glyph-pages-timeout state=%s cache=%s\n",state.description.UTF8String,cache.description.UTF8String);return 83;}NSDictionary *denseStats=[terminal metalCacheDiagnosticsForRendererSelfTest];if([denseStats[@"monoAtlasPages"] unsignedIntegerValue]<2||[denseStats[@"monoAtlasPages"] unsignedIntegerValue]>4||![terminal.diagnosticState[@"renderer"] isEqual:@"metal"]){[window close];fprintf(stderr,"renderer-cache-self-test failed stage=glyph-pages stats=%s renderer=%s\n",denseStats.description.UTF8String,[terminal.diagnosticState[@"renderer"] UTF8String]);return 84;}
    NSMutableDictionary *pressureImages=[NSMutableDictionary dictionary];for(NSUInteger index=0;index<40;index++){CGImageRef image=TCreateCacheFixtureImage(index);if(!image){[window close];fputs("renderer-cache-self-test failed stage=image-fixture\n",stderr);return 85;}pressureImages[@(((index/10)<<16)|(index%10))]=CFBridgingRelease(image);}TRenderSnapshot *pressure=TCacheFixtureSnapshot(base,2003,pressureImages);[terminal presentSnapshotForRendererSelfTest:pressure];if(!TWaitForMetalGeneration(terminal,pressure.generation,5)){[window close];fputs("renderer-cache-self-test failed stage=pressure-timeout\n",stderr);return 86;}NSDictionary *pressureStats=[terminal metalCacheDiagnosticsForRendererSelfTest];NSUInteger imageBytes=[pressureStats[@"imageBytes"] unsignedIntegerValue],imageBudget=[pressureStats[@"imageBudget"] unsignedIntegerValue];if(imageBytes>imageBudget||[pressureStats[@"imageEntries"] unsignedIntegerValue]>=pressureImages.count||![pressureStats[@"imageEvictions"] unsignedIntegerValue]){[window close];fprintf(stderr,"renderer-cache-self-test failed stage=image-bound stats=%s\n",pressureStats.description.UTF8String);return 87;}
    NSMutableDictionary *warmImages=[NSMutableDictionary dictionary];NSUInteger retained=0;for(NSNumber *key in pressureImages){warmImages[key]=pressureImages[key];if(++retained==16)break;}for(uint64_t generation=2004;generation<2244;generation++){TRenderSnapshot *frameSnapshot=TCacheFixtureSnapshot(base,generation,warmImages);[terminal presentSnapshotForRendererSelfTest:frameSnapshot];if(!TWaitForMetalGeneration(terminal,generation,2)){[window close];fprintf(stderr,"renderer-cache-self-test failed stage=soak-timeout generation=%llu\n",(unsigned long long)generation);return 88;}}NSDictionary *soakStats=[terminal metalCacheDiagnosticsForRendererSelfTest];if([soakStats[@"imageBytes"] unsignedIntegerValue]>[soakStats[@"imageBudget"] unsignedIntegerValue]||[soakStats[@"imageEntries"] unsignedIntegerValue]>32){[window close];fprintf(stderr,"renderer-cache-self-test failed stage=soak-bound stats=%s\n",soakStats.description.UTF8String);return 89;}
    [terminal purgeMetalCachesForRendererSelfTest];NSDictionary *purged=[terminal metalCacheDiagnosticsForRendererSelfTest];if([purged[@"glyphEntries"] unsignedIntegerValue]||[purged[@"imageEntries"] unsignedIntegerValue]||[purged[@"imageBytes"] unsignedIntegerValue]||[purged[@"colorAtlasAllocated"] boolValue]||[purged[@"monoAtlasPages"] unsignedIntegerValue]!=1||![purged[@"memoryPurges"] unsignedIntegerValue]){[window close];fprintf(stderr,"renderer-cache-self-test failed stage=purge stats=%s\n",purged.description.UTF8String);return 90;}TRenderSnapshot *recovered=TCacheFixtureSnapshot(base,2244,base.images);[terminal presentSnapshotForRendererSelfTest:recovered];if(!TWaitForMetalGeneration(terminal,recovered.generation,3)){[window close];fputs("renderer-cache-self-test failed stage=recovery-timeout\n",stderr);return 91;}NSDictionary *recoveredStats=[terminal metalCacheDiagnosticsForRendererSelfTest];if(![recoveredStats[@"colorAtlasAllocated"] boolValue]||![recoveredStats[@"glyphEntries"] unsignedIntegerValue]||[recoveredStats[@"imageEntries"] unsignedIntegerValue]!=1){[window close];fprintf(stderr,"renderer-cache-self-test failed stage=recovery stats=%s\n",recoveredStats.description.UTF8String);return 92;}[window close];fprintf(stdout,"renderer-cache-self-test ok mono-pages=%lu image-bytes=%lu budget=%lu evictions=%lu soak-frames=240 purge-recovery=yes cache-bytes=%lu\n",(unsigned long)[denseStats[@"monoAtlasPages"] unsignedIntegerValue],(unsigned long)imageBytes,(unsigned long)imageBudget,(unsigned long)[pressureStats[@"imageEvictions"] unsignedIntegerValue],(unsigned long)[recoveredStats[@"totalCacheBytes"] unsignedIntegerValue]);return 0;
}

static int TRunRendererSchedulerSelfTest(void) {
    if(getenv("CI")){TConfig *config=[TConfig new];config.renderer=@"appkit";config.shell=@"/usr/bin/true";config.shellArguments=@[];TTerminalView *terminal=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,720,440) config:config];TRenderSnapshot *snapshot=TParityFixture(terminal.renderSnapshot,4000,@"block",YES,NO,NO,NO,2);if(!snapshot.isValid){fputs("renderer-scheduler-self-test failed stage=headless-snapshot\n",stderr);return 100;}fputs("renderer-scheduler-self-test ok mode=headless-ci semantic=exact display-link-gate=requires-metal-host\n",stdout);return 0;}
    [TApplication sharedApplication];TConfig *config=[TConfig new];config.renderer=@"metal";config.blur=NO;config.shell=@"/usr/bin/true";config.shellArguments=@[];NSWindow *window=[[NSWindow alloc]initWithContentRect:NSMakeRect(0,0,720,440) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];window.releasedWhenClosed=NO;TTerminalView *terminal=[[TTerminalView alloc]initWithFrame:window.contentView.bounds config:config];terminal.activeTerminal=YES;window.contentView=terminal;[window orderFront:nil];[window displayIfNeeded];if(![terminal.diagnosticState[@"renderer"] isEqual:@"metal"]){[window close];fputs("renderer-scheduler-self-test ok metal=unavailable semantic-only\n",stdout);return 0;}
    TRenderSnapshot *base=TParityFixture(terminal.renderSnapshot,4000,@"block",YES,NO,NO,NO,2);if(![terminal configureRendererForSnapshotSelfTest:base]){[window close];fputs("renderer-scheduler-self-test failed stage=configure\n",stderr);return 101;}
    setenv("TERMATICA_TEST_DRAWABLE_MISS","1",1);
    [terminal presentSnapshotForRendererSelfTest:base];
    BOOL recovered=TWaitForMetalGeneration(terminal,base.generation,3);
    unsetenv("TERMATICA_TEST_DRAWABLE_MISS");
    if(!recovered){[window close];fputs("renderer-scheduler-self-test failed stage=initial-timeout\n",stderr);return 102;}
    const uint64_t first=4001,last=5000;for(uint64_t generation=first;generation<=last;generation++)[terminal presentSnapshotForRendererSelfTest:TCacheFixtureSnapshot(base,generation,base.images)];if(!TWaitForMetalGeneration(terminal,last,5)){NSDictionary *stats=[terminal metalSchedulerDiagnosticsForRendererSelfTest];[window close];fprintf(stderr,"renderer-scheduler-self-test failed stage=burst-timeout stats=%s\n",stats.description.UTF8String);return 103;}
    [terminal presentSnapshotForRendererSelfTest:TCacheFixtureSnapshot(base,3999,base.images)];NSDictionary *stats=[terminal metalSchedulerDiagnosticsForRendererSelfTest];BOOL valid=[stats[@"pendingSnapshots"] unsignedIntegerValue]<=1&&[stats[@"maximumInFlightFrames"] unsignedIntegerValue]<=1&&[stats[@"coalescedSnapshots"] unsignedIntegerValue]>0&&[stats[@"generationReversals"] unsignedIntegerValue]==0&&[stats[@"lastAcceptedGeneration"] unsignedLongLongValue]==last&&[stats[@"lastSubmittedGeneration"] unsignedLongLongValue]==last;if(!valid){[window close];fprintf(stderr,"renderer-scheduler-self-test failed stage=bounded-monotonic stats=%s\n",stats.description.UTF8String);return 104;}
    TRenderMetrics resized=base.metrics;resized.viewportWidth+=17;resized.viewportHeight+=13;TRenderSnapshot *resizeSnapshot=[[TRenderSnapshot alloc]initWithGeneration:last+2 metrics:resized cells:base.cells cellRows:nil underlineStyles:base.underlineStyles selectionMask:base.selectionMask searchMask:base.searchMask linkMask:base.linkMask graphemes:base.graphemes style:base.style links:base.links images:base.images cursorX:base.cursorX cursorY:base.cursorY cursorVisible:base.cursorVisible historyCount:base.historyCount historyOffset:base.historyOffset fullDamage:YES damagedRows:NSMakeRange(0,resized.rows)];CFAbsoluteTime resizeStart=CFAbsoluteTimeGetCurrent();if(![terminal configureRendererForSnapshotSelfTest:resizeSnapshot]||![terminal.diagnosticState[@"rendererSurfaceHidden"] boolValue]){[window close];fputs("renderer-scheduler-self-test failed stage=resize-configure\n",stderr);return 105;}[terminal presentSnapshotForRendererSelfTest:TCacheFixtureSnapshot(base,last+1,base.images)];NSDate *staleDeadline=[NSDate dateWithTimeIntervalSinceNow:0.05];while(staleDeadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];if([terminal.diagnosticState[@"renderGeneration"] unsignedLongLongValue]>=last+1||![terminal.diagnosticState[@"rendererSurfaceHidden"] boolValue]){[window close];fputs("renderer-scheduler-self-test failed stage=stale-resize-frame\n",stderr);return 106;}[terminal presentSnapshotForRendererSelfTest:resizeSnapshot];if(!TWaitForMetalGeneration(terminal,last+2,2)){[window close];fputs("renderer-scheduler-self-test failed stage=resize-timeout\n",stderr);return 107;}NSDate *revealDeadline=[NSDate dateWithTimeIntervalSinceNow:0.1];while([terminal.diagnosticState[@"rendererSurfaceHidden"] boolValue]&&revealDeadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];if([terminal.diagnosticState[@"rendererSurfaceHidden"] boolValue]){[window close];fputs("renderer-scheduler-self-test failed stage=resize-reveal\n",stderr);return 108;}double resizeMilliseconds=(CFAbsoluteTimeGetCurrent()-resizeStart)*1000.0;stats=[terminal metalSchedulerDiagnosticsForRendererSelfTest];BOOL displayLinkActive=[stats[@"displayLinkActive"] boolValue];[window close];fprintf(stdout,"renderer-scheduler-self-test ok burst=%llu coalesced=%lu max-in-flight=%lu reversals=%lu stale-resize-dropped=yes resize-ms=%.3f display-link=%s\n",(unsigned long long)(last-first+1),(unsigned long)[stats[@"coalescedSnapshots"] unsignedIntegerValue],(unsigned long)[stats[@"maximumInFlightFrames"] unsignedIntegerValue],(unsigned long)[stats[@"generationReversals"] unsignedIntegerValue],resizeMilliseconds,displayLinkActive?"active":"immediate-fallback");return 0;
}

static int TRunRendererSelfTest(void) {
    [TApplication sharedApplication];
    BOOL headlessCI=getenv("CI")!=NULL;
    if(headlessCI){
        setenv("TERMATICA_METAL_FORCE_FAILURE","1",1);TConfig *headlessConfig=[TConfig new];headlessConfig.renderer=@"metal";TTerminalView *headless=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,640,400) config:headlessConfig];unsetenv("TERMATICA_METAL_FORCE_FAILURE");
        NSDictionary *headlessState=headless.diagnosticState;if(![headlessState[@"renderer"] isEqual:@"appkit"]||![headlessState[@"metalFailed"] boolValue]){fprintf(stderr,"renderer-self-test failed stage=headless-fallback renderer=%s metalFailed=%d\n",[headlessState[@"renderer"] UTF8String],[headlessState[@"metalFailed"] boolValue]);return 46;}
        [headless consumeData:[@"headless fallback renders" dataUsingEncoding:NSUTF8StringEncoding]];if(![[headless visibleText] containsString:@"headless fallback renders"]){fprintf(stderr,"renderer-self-test failed stage=headless-content\n");return 47;}
        fprintf(stdout,"renderer-self-test ok mode=headless-ci fallback=appkit\n");return 0;
    }
    setenv("TERMATICA_METAL_VALIDATE_PIXELS","1",1);
    TConfig *config=[TConfig new];config.renderer=@"metal";config.blur=NO;config.glow=config.scanlines=config.vignette=0;config.shell=@"/usr/bin/true";config.shellArguments=@[];
    NSWindow *window=[[NSWindow alloc]initWithContentRect:NSMakeRect(0,0,720,440) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed=NO;
    TTerminalView *terminal=[[TTerminalView alloc]initWithFrame:window.contentView.bounds config:config];terminal.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;terminal.activeTerminal=YES;window.contentView=terminal;
    unsetenv("TERMATICA_METAL_VALIDATE_PIXELS");
    if(![terminal.diagnosticState[@"renderer"] isEqual:@"metal"]){window.contentView=nil;terminal=nil;window=nil;fprintf(stdout,"renderer-self-test ok metal=unavailable fallback=appkit\n");return 0;}
    [window makeFirstResponder:terminal];[window orderFront:nil];
    NSString *tinyPNG=@"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=";NSString *fixture=[NSString stringWithFormat:@"\033[2J\033[HMetal ASCII \033[31mred\033[0m λ漢字🙂 e\u0301\r\n\033[4:3munderline\033[0m\033]1337;File=inline=1:%@\a",tinyPNG];
    [terminal consumeData:[fixture dataUsingEncoding:NSUTF8StringEncoding]];
    TRenderSnapshot *first=[terminal renderSnapshot],*second=[terminal renderSnapshot];if(!first.isValid||!second.isValid||second.generation<=first.generation){fprintf(stderr,"renderer-self-test failed stage=snapshot first=%llu second=%llu\n",(unsigned long long)first.generation,(unsigned long long)second.generation);[window close];return 40;}
    [terminal setNeedsDisplay:YES];NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:3];
    while((![terminal.diagnosticState[@"metalFrameVaried"] boolValue]||[terminal.diagnosticState[@"renderGeneration"] unsignedLongLongValue]<second.generation)&&deadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    NSDictionary *state=terminal.diagnosticState;if(![state[@"renderer"] isEqual:@"metal"]||[state[@"renderGeneration"] unsignedLongLongValue]==0||![state[@"metalFrameVaried"] boolValue]||[state[@"metalFrameChecksum"] unsignedLongLongValue]==0){fprintf(stderr,"renderer-self-test failed stage=pixel-readback renderer=%s generation=%llu varied=%d checksum=%llu\n",[state[@"renderer"] UTF8String],(unsigned long long)[state[@"renderGeneration"] unsignedLongLongValue],[state[@"metalFrameVaried"] boolValue],(unsigned long long)[state[@"metalFrameChecksum"] unsignedLongLongValue]);[window close];return 41;}
    for(NSUInteger i=0;i<50;i++){[terminal setFrameSize:NSMakeSize(640+(i%7)*17,380+(i%5)*13)];uint64_t generation=[terminal presentFrameForBenchmark];NSDate *resizeDeadline=[NSDate dateWithTimeIntervalSinceNow:1];while([terminal.diagnosticState[@"renderGeneration"] unsignedLongLongValue]<generation&&resizeDeadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];if([terminal.diagnosticState[@"renderGeneration"] unsignedLongLongValue]<generation){fprintf(stderr,"renderer-self-test failed stage=resize-timeout iteration=%lu\n",(unsigned long)i);[window close];return 48;}if(![terminal.diagnosticState[@"renderer"] isEqual:@"metal"]){fprintf(stderr,"renderer-self-test failed stage=resize iteration=%lu\n",(unsigned long)i);[window close];return 44;}}
    setenv("TERMATICA_METAL_FORCE_COMMAND_FAILURE","1",1);[terminal presentFrameForBenchmark];NSDate *failureDeadline=[NSDate dateWithTimeIntervalSinceNow:2];while([terminal.diagnosticState[@"renderer"] isEqual:@"metal"]&&failureDeadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];unsetenv("TERMATICA_METAL_FORCE_COMMAND_FAILURE");if(![terminal.diagnosticState[@"renderer"] isEqual:@"appkit"]||![[terminal visibleText] containsString:@"Metal ASCII"]){fprintf(stderr,"renderer-self-test failed stage=command-fallback renderer=%s text=%s\n",[terminal.diagnosticState[@"renderer"] UTF8String],[terminal visibleText].UTF8String);[window close];return 45;}
    [window close];terminal=nil;window=nil;
    setenv("TERMATICA_METAL_FORCE_FAILURE","1",1);TConfig *fallbackConfig=[TConfig new];fallbackConfig.renderer=@"metal";TTerminalView *fallback=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,640,400) config:fallbackConfig];unsetenv("TERMATICA_METAL_FORCE_FAILURE");
    NSDictionary *fallbackState=fallback.diagnosticState;if(![fallbackState[@"renderer"] isEqual:@"appkit"]||![fallbackState[@"metalFailed"] boolValue]){fprintf(stderr,"renderer-self-test failed stage=init-fallback renderer=%s metalFailed=%d\n",[fallbackState[@"renderer"] UTF8String],[fallbackState[@"metalFailed"] boolValue]);return 42;}
    [fallback consumeData:[@"fallback still renders" dataUsingEncoding:NSUTF8StringEncoding]];NSBitmapImageRep *bitmap=[fallback bitmapImageRepForCachingDisplayInRect:fallback.bounds];if(!bitmap){fprintf(stderr,"renderer-self-test failed stage=appkit-bitmap\n");return 43;}[fallback cacheDisplayInRect:fallback.bounds toBitmapImageRep:bitmap];
    fprintf(stdout,"renderer-self-test ok mode=pixel-readback metal-generation=%llu checksum=%llu fallback=appkit\n",(unsigned long long)[state[@"renderGeneration"] unsignedLongLongValue],(unsigned long long)[state[@"metalFrameChecksum"] unsignedLongLongValue]);return 0;
}

static int TRunRendererSwitchSelfTest(void) {
    [TApplication sharedApplication];
    if(getenv("CI")){
        TConfig *headlessConfig=[TConfig new];headlessConfig.renderer=@"appkit";headlessConfig.shell=@"/usr/bin/true";headlessConfig.shellArguments=@[];TTerminalView *headless=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,720,440) config:headlessConfig];[headless consumeData:[@"Headless renderer switch preserves λ漢字🙂" dataUsingEncoding:NSUTF8StringEncoding]];
        setenv("TERMATICA_METAL_FORCE_FAILURE","1",1);headlessConfig.renderer=@"metal";[headless reloadAppearance];unsetenv("TERMATICA_METAL_FORCE_FAILURE");NSDictionary *fallbackState=headless.diagnosticState;if(![fallbackState[@"renderer"] isEqual:@"appkit"]||![fallbackState[@"metalFailed"] boolValue]||![[headless visibleText] containsString:@"λ漢字🙂"]){fprintf(stderr,"renderer-switch-self-test failed stage=headless-fallback renderer=%s metalFailed=%d\n",[fallbackState[@"renderer"] UTF8String],[fallbackState[@"metalFailed"] boolValue]);return 100;}
        headlessConfig.renderer=@"appkit";[headless reloadAppearance];if(![headless.diagnosticState[@"renderer"] isEqual:@"appkit"]){fputs("renderer-switch-self-test failed stage=headless-appkit-restore\n",stderr);return 101;}fputs("renderer-switch-self-test ok mode=headless-ci forced-fallback=appkit state-preserved=yes\n",stdout);return 0;
    }
    TConfig *config=[TConfig new];config.renderer=@"appkit";config.blur=NO;config.glow=config.scanlines=config.vignette=0;config.shell=@"/usr/bin/true";config.shellArguments=@[];
    NSWindow *window=[[NSWindow alloc]initWithContentRect:NSMakeRect(0,0,720,440) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed=NO;
    TTerminalView *terminal=[[TTerminalView alloc]initWithFrame:window.contentView.bounds config:config];terminal.autoresizingMask=NSViewWidthSizable|NSViewHeightSizable;terminal.activeTerminal=YES;window.contentView=terminal;[window orderFront:nil];[window displayIfNeeded];
    NSString *fixture=@"Renderer switch keeps ASCII, Unicode λ漢字🙂, combining e\u0301, and terminal state";[terminal consumeData:[fixture dataUsingEncoding:NSUTF8StringEncoding]];
    if(![terminal.diagnosticState[@"renderer"] isEqual:@"appkit"]){fprintf(stderr,"renderer-switch-self-test failed stage=initial-appkit renderer=%s\n",[terminal.diagnosticState[@"renderer"] UTF8String]);[window close];return 93;}
    for(NSUInteger cycle=0;cycle<3;cycle++){
        config.renderer=@"metal";[terminal reloadAppearance];NSDictionary *metalState=terminal.diagnosticState;
        if(![metalState[@"renderer"] isEqual:@"metal"]){if([metalState[@"metalFailed"] boolValue]){[window close];fputs("renderer-switch-self-test ok metal=unavailable semantic-only appkit-state-preserved=yes\n",stdout);return 0;}fprintf(stderr,"renderer-switch-self-test failed stage=select-metal cycle=%lu renderer=%s\n",(unsigned long)cycle,[metalState[@"renderer"] UTF8String]);[window close];return 94;}
        uint64_t generation=[terminal presentFrameForBenchmark];if(!TWaitForMetalGeneration(terminal,generation,3)){fprintf(stderr,"renderer-switch-self-test failed stage=metal-present cycle=%lu expected=%llu actual=%llu\n",(unsigned long)cycle,(unsigned long long)generation,(unsigned long long)[terminal.diagnosticState[@"renderGeneration"] unsignedLongLongValue]);[window close];return 95;}
        if(![[terminal visibleText] containsString:@"Renderer switch keeps ASCII"]||![[terminal visibleText] containsString:@"λ漢字🙂"]){fprintf(stderr,"renderer-switch-self-test failed stage=metal-content cycle=%lu\n",(unsigned long)cycle);[window close];return 96;}
        config.renderer=@"appkit";[terminal reloadAppearance];if(![terminal.diagnosticState[@"renderer"] isEqual:@"appkit"]){fprintf(stderr,"renderer-switch-self-test failed stage=select-appkit cycle=%lu renderer=%s\n",(unsigned long)cycle,[terminal.diagnosticState[@"renderer"] UTF8String]);[window close];return 97;}
        NSBitmapImageRep *bitmap=[terminal bitmapImageRepForCachingDisplayInRect:terminal.bounds];if(!bitmap){fprintf(stderr,"renderer-switch-self-test failed stage=appkit-surface cycle=%lu\n",(unsigned long)cycle);[window close];return 98;}[terminal cacheDisplayInRect:terminal.bounds toBitmapImageRep:bitmap];
        if(![[terminal visibleText] containsString:@"terminal state"]){fprintf(stderr,"renderer-switch-self-test failed stage=appkit-content cycle=%lu\n",(unsigned long)cycle);[window close];return 99;}
    }
    [window close];fputs("renderer-switch-self-test ok cycles=3 appkit-to-metal=yes metal-to-appkit=yes state-preserved=yes\n",stdout);return 0;
}

static void TWriteBenchmarkJSON(NSData *json) {const uint8_t *bytes=json.bytes;NSUInteger remaining=json.length;while(remaining){ssize_t written=write(STDOUT_FILENO,bytes,remaining);if(written<=0)break;bytes+=written;remaining-=(NSUInteger)written;}write(STDOUT_FILENO,"\n",1);}

static int TRunMetalBenchmark(NSUInteger requestedFrames) {
    [TApplication sharedApplication];NSUInteger frames=MAX((NSUInteger)30,MIN((NSUInteger)1200,requestedFrames?:240));
    TConfig *config=[TConfig new];config.renderer=@"metal";config.blur=NO;config.glow=config.scanlines=config.vignette=0;config.shell=@"/usr/bin/true";config.shellArguments=@[];config.scrollback=10000;
    NSWindow *window=[[NSWindow alloc]initWithContentRect:NSMakeRect(0,0,1000,700) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];window.releasedWhenClosed=NO;TTerminalView *terminal=[[TTerminalView alloc]initWithFrame:window.contentView.bounds config:config];terminal.activeTerminal=YES;window.contentView=terminal;[window makeFirstResponder:terminal];[window orderFront:nil];
    if(![terminal.diagnosticState[@"renderer"] isEqual:@"metal"]){[window close];fputs("Metal unavailable\n",stderr);return 2;}
    NSMutableString *history=[NSMutableString string];for(NSUInteger i=0;i<5000;i++)[history appendFormat:@"metal-frame-%05lu ASCII λ漢字🙂 e\u0301 \033[38;2;89;194;255mcolor\033[0m\r\n",(unsigned long)i];[terminal consumeData:[history dataUsingEncoding:NSUTF8StringEncoding]];[terminal scrollByLines:1000];
    for(NSUInteger i=0;i<8;i++){uint64_t generation=[terminal presentFrameForBenchmarkWithScrollDelta:0];while([terminal.diagnosticState[@"renderGeneration"] unsignedLongLongValue]<generation)usleep(25);}
    double *paint=calloc(frames,sizeof(double)),*snapshotBuild=calloc(frames,sizeof(double)),*cpuEncode=calloc(frames,sizeof(double)),*gpuExecution=calloc(frames,sizeof(double)),*snapshotWait=calloc(frames,sizeof(double)),*gpuCompletion=calloc(frames,sizeof(double)),*presentInterval=calloc(frames,sizeof(double));for(NSUInteger i=0;i<frames;i++){@autoreleasepool{uint64_t generation=[terminal presentFrameForBenchmarkWithScrollDelta:(i%120)<60?1:-1];while([terminal.diagnosticState[@"renderGeneration"] unsignedLongLongValue]<generation)usleep(25);NSDictionary *timing=terminal.diagnosticState;snapshotBuild[i]=[timing[@"snapshotBuildMs"] doubleValue];cpuEncode[i]=[timing[@"metalCPUEncodeMs"] doubleValue];gpuExecution[i]=[timing[@"metalGPUExecutionMs"] doubleValue];snapshotWait[i]=[timing[@"metalSnapshotWaitMs"] doubleValue];gpuCompletion[i]=[timing[@"metalGPUCompletionMs"] doubleValue];presentInterval[i]=[timing[@"metalPresentIntervalMs"] doubleValue];paint[i]=snapshotBuild[i]+cpuEncode[i]+gpuExecution[i];}}
    NSDictionary *(^percentiles)(double *)=^NSDictionary *(double *values){return @{@"p50":@(TPercentile(values,frames,0.50)),@"p95":@(TPercentile(values,frames,0.95)),@"p99":@(TPercentile(values,frames,0.99))};};NSUInteger missed60=0,missed120=0,missed240=0;for(NSUInteger i=0;i<frames;i++){if(paint[i]>16.667)missed60++;if(paint[i]>8.333)missed120++;if(paint[i]>4.167)missed240++;}NSDictionary *paintStats=percentiles(paint),*snapshotStats=percentiles(snapshotBuild),*encodeStats=percentiles(cpuEncode),*gpuStats=percentiles(gpuExecution),*waitStats=percentiles(snapshotWait),*completionStats=percentiles(gpuCompletion),*intervalStats=percentiles(presentInterval);free(paint);free(snapshotBuild);free(cpuEncode);free(gpuExecution);free(snapshotWait);free(gpuCompletion);free(presentInterval);uint64_t generation=[terminal.diagnosticState[@"renderGeneration"] unsignedLongLongValue];NSDictionary *cache=[terminal metalCacheDiagnosticsForRendererSelfTest],*scheduler=[terminal metalSchedulerDiagnosticsForRendererSelfTest];[window close];
    NSDictionary *result=@{@"schema_version":@5,@"engine":@"Termatica Core/Metal",@"methodology":@"snapshot build plus CPU command encoding plus GPU execution; excludes refresh wait, display-vsync wait, and scanout; scheduler timings are reported separately",@"frames":@(frames),@"generation":@(generation),@"cache":cache?:@{},@"scheduler":scheduler?:@{},@"paint_ms":@{@"p50":paintStats[@"p50"],@"p95":paintStats[@"p95"],@"p99":paintStats[@"p99"],@"over_60hz_budget":@(missed60),@"over_120hz_budget":@(missed120),@"over_240hz_budget":@(missed240)},@"stages_ms":@{@"snapshot_build":snapshotStats,@"cpu_encode":encodeStats,@"gpu_execution":gpuStats,@"snapshot_wait":waitStats,@"gpu_completion":completionStats,@"present_interval":intervalStats}};NSData *json=[NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:nil];TWriteBenchmarkJSON(json);return 0;
}

static int TRunCoreBenchmark(NSUInteger requestedBytes) {
    [TApplication sharedApplication];NSUInteger bytes=MAX((NSUInteger)1048576,MIN((NSUInteger)268435456,requestedBytes?:33554432));TConfig *config=[TConfig new];config.scrollback=2000;TTerminalView *terminal=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,1200,800) config:config];NSArray<NSDictionary *> *cases=@[@{@"name":@"ascii",@"pattern":@"benchmark plain terminal text 0123456789 abcdefghijklmnopqrstuvwxyz\r\n"},@{@"name":@"unicode",@"pattern":@"Unicode λ漢字🙂 composed e\u0301 terminal rendering\r\n"},@{@"name":@"csi",@"pattern":@"\033[38;2;89;194;255mcyan\033[0m \033[1mbold\033[0m \033[2Kbenchmark\r\n"}];NSMutableArray *results=[NSMutableArray array];
    for(NSDictionary *item in cases){NSData *pattern=[item[@"pattern"] dataUsingEncoding:NSUTF8StringEncoding];NSMutableData *chunk=[NSMutableData dataWithCapacity:32768];while(chunk.length+pattern.length<=32768)[chunk appendData:pattern];NSUInteger consumed=0;CFAbsoluteTime start=CFAbsoluteTimeGetCurrent();while(consumed<bytes){NSUInteger take=MIN(chunk.length,bytes-consumed);[terminal consumeData:take==chunk.length?chunk:[chunk subdataWithRange:NSMakeRange(0,take)]];consumed+=take;}double seconds=CFAbsoluteTimeGetCurrent()-start,mbps=(double)consumed/1048576.0/MAX(0.000001,seconds);[results addObject:@{@"case":item[@"name"],@"bytes":@(consumed),@"seconds":@(seconds),@"mib_per_second":@(mbps)}];}
    NSData *json=[NSJSONSerialization dataWithJSONObject:@{@"engine":@"Termatica Core/AppKit",@"bytes_per_case":@(bytes),@"results":results} options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:nil];TWriteBenchmarkJSON(json);return 0;
}

typedef struct {uint64_t hash;NSUInteger asciiBytes,codepoints,controls,escapes,csi,strings;} TDecoderMetrics;
typedef struct {uint32_t values[16];NSUInteger count;} TDecoderCodepointCapture;
static void TCaptureCodepoints(void *context,const uint32_t *values,size_t count){TDecoderCodepointCapture *capture=context;for(size_t i=0;i<count&&capture->count<16;i++)capture->values[capture->count++]=values[i];}
static inline void TDecoderMetricMix(TDecoderMetrics *metrics,uint64_t value){metrics->hash^=value+0x9e3779b97f4a7c15ULL+(metrics->hash<<6)+(metrics->hash>>2);}
static void TMetricASCII(void *context,const uint8_t *bytes,size_t length){TDecoderMetrics *m=context;m->asciiBytes+=length;for(size_t i=0;i<length;i++)TDecoderMetricMix(m,bytes[i]);}
static void TMetricCodepoint(void *context,uint32_t value){TDecoderMetrics *m=context;m->codepoints++;TDecoderMetricMix(m,0x100000000ULL|value);}
static void TMetricControl(void *context,uint8_t value){TDecoderMetrics *m=context;m->controls++;TDecoderMetricMix(m,0x200000000ULL|value);}
static void TMetricEscape(void *context,uint8_t value){TDecoderMetrics *m=context;m->escapes++;TDecoderMetricMix(m,0x300000000ULL|value);}
static void TMetricCSI(void *context,uint8_t finalByte,uint8_t prefix,uint8_t intermediate,const int *parameters,size_t count){TDecoderMetrics *m=context;m->csi++;TDecoderMetricMix(m,0x400000000ULL|((uint64_t)prefix<<16)|((uint64_t)intermediate<<8)|finalByte);for(size_t i=0;i<count;i++)TDecoderMetricMix(m,(uint32_t)parameters[i]);}
static void TMetricString(void *context,const uint8_t *bytes,size_t length){TDecoderMetrics *m=context;m->strings++;TDecoderMetricMix(m,0x500000000ULL|length);for(size_t i=0;i<length;i++)TDecoderMetricMix(m,bytes[i]);}
static TDecoderSink TMetricSink(TDecoderMetrics *metrics){return (TDecoderSink){.context=metrics,.ascii=TMetricASCII,.codepoint=TMetricCodepoint,.control=TMetricControl,.escape=TMetricEscape,.csi=TMetricCSI,.string=TMetricString};}

static int TRunDecoderSelfTest(void) {
    NSMutableData *fixture=[[@"01234567890123456789012345678901234567890\033]6;ignored\033\\visible\033]0;title\a\033_Ga=q;AA\aok\033_Ga=q;AB\033\\plain λ漢字🙂 e\u0301\r\n\033[38;2;89;194;255mcolor\033[0m\033]0;title\a\033Pbsu\033\\" dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];const uint8_t invalid[]={0xF0,0x28,0x8C,0x28};[fixture appendBytes:invalid length:sizeof(invalid)];
    TDecoderMetrics expected={.hash=1469598103934665603ULL};TDecoderState decoder;TDecoderInit(&decoder);TDecoderSink sink=TMetricSink(&expected);TDecoderConsume(&decoder,fixture.bytes,fixture.length,&sink);TDecoderDestroy(&decoder);
    for(NSUInteger chunkSize=1;chunkSize<=31;chunkSize++){
        TDecoderMetrics actual={.hash=1469598103934665603ULL};TDecoderInit(&decoder);sink=TMetricSink(&actual);
        for(NSUInteger offset=0;offset<fixture.length;offset+=chunkSize){NSUInteger length=MIN(chunkSize,fixture.length-offset);TDecoderConsume(&decoder,(const uint8_t *)fixture.bytes+offset,length,&sink);}
        TDecoderDestroy(&decoder);
        if(memcmp(&expected,&actual,sizeof(expected))!=0){fprintf(stderr,"decoder chunk mismatch at %lu\n",(unsigned long)chunkSize);return 1;}
    }
    NSMutableData *ignoredOSC=[NSMutableData data];NSMutableData *payload=[NSMutableData dataWithLength:8024];memset(payload.mutableBytes,'x',payload.length);
    for(NSUInteger i=0;i<3;i++){[ignoredOSC appendBytes:"\033]6;" length:4];[ignoredOSC appendData:payload];[ignoredOSC appendBytes:"\a" length:1];}[ignoredOSC appendBytes:"after" length:5];
    const NSUInteger ignoredChunks[]={1,2,3,4,7,31,255,4096,8024,8192};
    for(NSUInteger test=0;test<sizeof(ignoredChunks)/sizeof(ignoredChunks[0]);test++){
        NSUInteger chunkSize=ignoredChunks[test];TDecoderMetrics actual={.hash=1469598103934665603ULL};TDecoderInit(&decoder);sink=TMetricSink(&actual);
        for(NSUInteger offset=0;offset<ignoredOSC.length;offset+=chunkSize){NSUInteger length=MIN(chunkSize,ignoredOSC.length-offset);TDecoderConsume(&decoder,(const uint8_t *)ignoredOSC.bytes+offset,length,&sink);}
        TDecoderDestroy(&decoder);
        if(actual.strings!=0||actual.asciiBytes!=5){fprintf(stderr,"ignored OSC 6 mismatch at %lu strings=%lu ascii=%lu\n",(unsigned long)chunkSize,(unsigned long)actual.strings,(unsigned long)actual.asciiBytes);return 2;}
    }
    const uint8_t validation[]={0xC0,0xAF,0xED,0xA0,0x80,0xF4,0x90,0x80,0x80,0xF0,0x9F,0x99,0x82,'\n'};const uint32_t validExpected[]={0xFFFD,0xFFFD,0xFFFD,0xFFFD,0x1F642};TDecoderCodepointCapture capture={0};TDecoderInit(&decoder);TDecoderSink validationSink={.context=&capture,.codepoints=TCaptureCodepoints};TDecoderConsume(&decoder,validation,sizeof(validation),&validationSink);TDecoderDestroy(&decoder);if(capture.count!=5||memcmp(capture.values,validExpected,sizeof(validExpected))!=0){fprintf(stderr,"UTF-8 scalar validation mismatch count=%lu\n",(unsigned long)capture.count);return 3;}
    fprintf(stdout,"decoder-self-test ok hash=%llu\n",(unsigned long long)expected.hash);return 0;
}

static int TRunDecoderBenchmark(NSUInteger requestedBytes) {
    NSUInteger bytes=MAX((NSUInteger)1048576,MIN((NSUInteger)268435456,requestedBytes?:33554432));
    NSArray<NSDictionary *> *cases=@[@{@"name":@"ascii",@"pattern":@"benchmark plain terminal text 0123456789 abcdefghijklmnopqrstuvwxyz\r\n"},@{@"name":@"unicode",@"pattern":@"Unicode λ漢字🙂 composed e\u0301 terminal decoding\r\n"},@{@"name":@"csi",@"pattern":@"\033[38;2;89;194;255mcyan\033[0m \033[1mbold\033[0m \033[2Kbenchmark\r\n"}];
    NSMutableArray *results=[NSMutableArray array];
    for(NSDictionary *item in cases){
        NSData *pattern=[item[@"pattern"] dataUsingEncoding:NSUTF8StringEncoding];NSMutableData *chunk=[NSMutableData dataWithCapacity:32768];while(chunk.length+pattern.length<=32768)[chunk appendData:pattern];
        TDecoderState decoder;TDecoderInit(&decoder);TDecoderMetrics metrics={.hash=1469598103934665603ULL};TDecoderSink sink=TMetricSink(&metrics);NSUInteger consumed=0;CFAbsoluteTime start=CFAbsoluteTimeGetCurrent();
        while(consumed<bytes){NSUInteger take=MIN(chunk.length,bytes-consumed);TDecoderConsume(&decoder,chunk.bytes,take,&sink);consumed+=take;}
        double seconds=CFAbsoluteTimeGetCurrent()-start;TDecoderDestroy(&decoder);[results addObject:@{@"case":item[@"name"],@"bytes":@(consumed),@"seconds":@(seconds),@"mib_per_second":@((double)consumed/1048576.0/MAX(0.000001,seconds)),@"event_hash":@(metrics.hash)}];
    }
    NSData *json=[NSJSONSerialization dataWithJSONObject:@{@"schema_version":@1,@"engine":@"Termatica C decoder",@"bytes_per_case":@(bytes),@"results":results} options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:nil];TWriteBenchmarkJSON(json);return 0;
}

static int TCompareDouble(const void *left,const void *right){double a=*(const double *)left,b=*(const double *)right;return a<b?-1:(a>b?1:0);}
static double TPercentile(double *values,NSUInteger count,double percentile){if(!count)return 0;qsort(values,count,sizeof(double),TCompareDouble);NSUInteger index=(NSUInteger)MIN((double)(count-1),ceil(percentile*(double)count)-1);return values[index];}
static NSDictionary *TRunEquivalentRendererCase(NSString *renderer,NSUInteger frames) {
    TConfig *config=[TConfig new];config.renderer=renderer;config.scrollback=10000;config.blur=NO;config.glow=config.scanlines=config.vignette=0;config.unicodeRendering=YES;config.shell=@"/usr/bin/true";config.shellArguments=@[];NSWindow *window=[[NSWindow alloc]initWithContentRect:NSMakeRect(0,0,1000,700) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];window.releasedWhenClosed=NO;TTerminalView *terminal=[[TTerminalView alloc]initWithFrame:window.contentView.bounds config:config];terminal.activeTerminal=YES;window.contentView=terminal;[window makeFirstResponder:terminal];[window orderFront:nil];[window displayIfNeeded];BOOL metal=[renderer isEqual:@"metal"];if(metal&&![terminal.diagnosticState[@"renderer"] isEqual:@"metal"]){[window close];return @{@"available":@NO,@"reason":@"Metal unavailable"};}
    NSMutableString *history=[NSMutableString string];for(NSUInteger i=0;i<5000;i++)[history appendFormat:@"renderer-frame-%05lu ASCII λ漢字🙂 é \033[38;2;89;194;255mcolor\033[0m\r\n",(unsigned long)i];[terminal consumeData:[history dataUsingEncoding:NSUTF8StringEncoding]];[terminal scrollByLines:1000];NSBitmapImageRep *bitmap=metal?nil:[terminal bitmapImageRepForCachingDisplayInRect:terminal.bounds];if(!metal&&!bitmap){[window close];return @{@"available":@NO,@"reason":@"AppKit bitmap allocation failed"};}
    for(NSUInteger i=0;i<8;i++){uint64_t generation=[terminal presentFrameForBenchmarkWithScrollDelta:0];if(metal){if(!TWaitForMetalGeneration(terminal,generation,3)){[window close];return @{@"available":@NO,@"reason":@"Metal warmup timeout"};}}else [terminal cacheDisplayInRect:terminal.bounds toBitmapImageRep:bitmap];}
    double *work=calloc(frames,sizeof(double)),*snapshotWait=calloc(frames,sizeof(double)),*cpuEncode=calloc(frames,sizeof(double)),*gpuExecution=calloc(frames,sizeof(double)),*gpuCompletion=calloc(frames,sizeof(double)),*presentInterval=calloc(frames,sizeof(double));BOOL completed=YES;for(NSUInteger i=0;i<frames;i++){@autoreleasepool{CFAbsoluteTime start=CFAbsoluteTimeGetCurrent();uint64_t generation=[terminal presentFrameForBenchmarkWithScrollDelta:(i%120)<60?1:-1];if(metal){if(!TWaitForMetalGeneration(terminal,generation,3)){completed=NO;break;}NSDictionary *timing=terminal.diagnosticState;work[i]=[timing[@"snapshotBuildMs"] doubleValue]+[timing[@"metalCPUEncodeMs"] doubleValue]+[timing[@"metalGPUExecutionMs"] doubleValue];snapshotWait[i]=[timing[@"metalSnapshotWaitMs"] doubleValue];cpuEncode[i]=[timing[@"metalCPUEncodeMs"] doubleValue];gpuExecution[i]=[timing[@"metalGPUExecutionMs"] doubleValue];gpuCompletion[i]=[timing[@"metalGPUCompletionMs"] doubleValue];presentInterval[i]=[timing[@"metalPresentIntervalMs"] doubleValue];}else{[terminal cacheDisplayInRect:terminal.bounds toBitmapImageRep:bitmap];work[i]=(CFAbsoluteTimeGetCurrent()-start)*1000.0;}}}
    if(!completed){free(work);free(snapshotWait);free(cpuEncode);free(gpuExecution);free(gpuCompletion);free(presentInterval);[window close];return @{@"available":@NO,@"reason":@"renderer frame timeout"};}NSUInteger over60=0,over120=0,over240=0;for(NSUInteger i=0;i<frames;i++){over60+=work[i]>16.667;over120+=work[i]>8.333;over240+=work[i]>4.167;}NSDictionary *(^percentiles)(double *)=^NSDictionary *(double *values){return @{@"p50":@(TPercentile(values,frames,0.50)),@"p95":@(TPercentile(values,frames,0.95)),@"p99":@(TPercentile(values,frames,0.99))};};NSDictionary *workStats=percentiles(work),*waitStats=percentiles(snapshotWait),*encodeStats=percentiles(cpuEncode),*gpuStats=percentiles(gpuExecution),*completionStats=percentiles(gpuCompletion),*intervalStats=percentiles(presentInterval),*scheduler=metal?[terminal metalSchedulerDiagnosticsForRendererSelfTest]:@{};free(work);free(snapshotWait);free(cpuEncode);free(gpuExecution);free(gpuCompletion);free(presentInterval);[window close];return @{@"available":@YES,@"frames":@(frames),@"work_ms":@{@"p50":workStats[@"p50"],@"p95":workStats[@"p95"],@"p99":workStats[@"p99"],@"over_60hz_budget":@(over60),@"over_120hz_budget":@(over120),@"over_240hz_budget":@(over240)},@"snapshot_wait_ms":waitStats,@"cpu_encode_ms":encodeStats,@"gpu_execution_ms":gpuStats,@"gpu_completion_ms":completionStats,@"present_interval_ms":intervalStats,@"scheduler":scheduler};
}
static inline uint64_t TBenchmarkNanoseconds(void){return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);}
static double TUsageSeconds(struct rusage usage){return usage.ru_utime.tv_sec+usage.ru_utime.tv_usec/1000000.0+usage.ru_stime.tv_sec+usage.ru_stime.tv_usec/1000000.0;}
static BOOL TProcessEnergy(struct rusage_info_v6 *usage){memset(usage,0,sizeof(*usage));return proc_pid_rusage(getpid(),RUSAGE_INFO_V6,(rusage_info_t *)usage)==0;}
// A synthetic event goes through normal key handling and the real PTY. The
// child is cat in raw mode. Require a frame containing each echoed byte.
static int TRunKeyBenchmark(NSString *renderer){
    [TApplication sharedApplication];
    BOOL metal=[renderer isEqual:@"metal"];
    if(!metal&&![renderer isEqual:@"appkit"])return 2;
    if(metal)setenv("TERMATICA_MEASURE_PRESENTATION","1",1);
    TConfig *config=[TConfig new];
    config.renderer=renderer;config.shell=@"/bin/zsh";
    config.shellArguments=@[@"-f",@"-c",@"stty raw -echo && printf '\\033[2J\\033[H>' && exec /bin/cat"];
    config.shellIntegration=NO;
    NSRect bounds=NSMakeRect(0,0,900,480);
    NSWindow *window=[[NSWindow alloc]initWithContentRect:bounds styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed=NO;
    TTerminalView *view=[[TTerminalView alloc]initWithFrame:bounds config:config];
    window.contentView=view;view.activeTerminal=YES;
    [window makeFirstResponder:view];[window orderFront:nil];
    if(![view.diagnosticState[@"renderer"] isEqual:renderer]||![view startShell])return 83;
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.35]];
    [view presentFrameForBenchmark];
    NSInteger maxHz=window.screen.maximumFramesPerSecond?:NSScreen.mainScreen.maximumFramesPerSecond;
    double times[60],gpu[60],display[60];
    NSUInteger matched=0;
    int rc=0;
    for(NSUInteger i=0;i<=60;i++){
        NSEvent *event=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:CACurrentMediaTime() windowNumber:window.windowNumber context:nil characters:@"x" charactersIgnoringModifiers:@"x" isARepeat:NO keyCode:7];
        double start=CACurrentMediaTime();
        if(i)[view keyDown:event];
        double minimum=i?start:0.000001;
        double presented=0,gpuEnd=0;
        do {
            [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.001]];
            presented=[view benchmarkEchoTimeAtColumn:i gpuEnd:&gpuEnd];
        }while(presented<minimum&&CACurrentMediaTime()-start<4);
        if(presented<minimum){
            fprintf(stderr,"No matching %s presentation at %lu\n",renderer.UTF8String,(unsigned long)i);
            rc=84;break;
        }
        if(i)times[i-1]=(presented-start)*1000;
        if(i&&metal&&gpuEnd>=start&&gpuEnd<=presented){
            gpu[matched]=(gpuEnd-start)*1000;
            display[matched++]=(presented-gpuEnd)*1000;
        }
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.025]];
    }
    [view stopShellTerminating:YES];[window close];
    if(rc)return rc;
    NSDictionary *result=@{@"renderer":renderer,@"samples":@60,
        @"endpoint":metal?@"CAMetalDrawable.presentedTime":@"end of drawRect",
        @"p50_ms":@(TPercentile(times,60,.50)),@"p95_ms":@(TPercentile(times,60,.95)),
        @"p99_ms":@(TPercentile(times,60,.99))};
    if(metal){
        NSMutableDictionary *stages=[result mutableCopy];
        stages[@"gpu_samples"]=@(matched);
        stages[@"presentation"]=config.immediatePresentation?@"immediate":(config.adaptivePresentation?@"adaptive":@"synchronized");
        stages[@"max_display_hz"]=@(maxHz);
        if(matched){
            stages[@"key_to_gpu_end_p50_ms"]=@(TPercentile(gpu,matched,.50));
            stages[@"gpu_end_to_present_p50_ms"]=@(TPercentile(display,matched,.50));
        }
        result=stages;
    }
    TWriteBenchmarkJSON([NSJSONSerialization dataWithJSONObject:result options:0 error:nil]);
    return 0;
}

// A long-running model test without a visible window or a live user session.
static int TRunSessionSoak(double seconds){
    if(!isfinite(seconds)||seconds<1||seconds>86400)return 2;
    [TApplication sharedApplication];
    TConfig *config=[TConfig new];
    config.renderer=@"appkit";config.scrollback=10000;config.unicodeRendering=YES;
    NSMutableArray<TTerminalView *> *views=[NSMutableArray array];
    for(int n=0;n<4;n++){
        TTerminalView *pane=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,840,480) config:config];
        [views addObject:pane];
    }
    NSMutableData *stream=[NSMutableData data];
    NSData *line=[@"\033[32m✓\033[0m file λ 漢字 👩‍💻 é 0123456789\r\nplain output\r\n" dataUsingEncoding:NSUTF8StringEncoding];
    for(int i=0;i<32;i++)[stream appendData:line];
    NSData *reset=[@"\033[3J\033[H" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *alternate=[@"\033[?1049h\033[Hstatus\033[?1049l" dataUsingEncoding:NSUTF8StringEncoding];
    CFTimeInterval start=CACurrentMediaTime(),checkpoint=start+60;
    uint64_t frames=0,bytes=0,cycles=0;
    double peak=TAppFootprintMiB();
    while(CACurrentMediaTime()-start<seconds)@autoreleasepool{
        NSUInteger index=frames%views.count,step=frames/views.count;
        TTerminalView *view=views[index];
        if(step%127==0)[view setFrameSize:NSMakeSize((step/127)%2?720:840,480)];
        if(step%1024==1023){[view consumeData:reset];cycles++;}
        if(step%63==0)[view consumeData:alternate];
        [view consumeData:stream];bytes+=stream.length;
        if(step%32==16)[view scrollByLines:128];
        if(step%32==20)[view scrollByLines:-10000];
        TRenderSnapshot *frame=[view consumeTestFrame:NO];
        TRenderSnapshot *full=[view consumeTestFrame:YES];
        if(!frame.isValid||frame.historyCount>config.scrollback||
           ![frame.cells isEqual:full.cells]||![frame.underlineStyles isEqual:full.underlineStyles]||
           frame.cursorX!=full.cursorX||frame.cursorY!=full.cursorY){
            fprintf(stderr,"session mismatch at frame %llu\n",frames);return 81;
        }
        frames++;
        if(frames%64==0){
            peak=MAX(peak,TAppFootprintMiB());
            if(peak>256)return 82;
            if(CACurrentMediaTime()>=checkpoint){
                fprintf(stderr,"%.0fs frames=%llu peak=%.1f MiB\n",checkpoint-start,frames,peak);
                checkpoint+=60;
            }
        }
        // Pace the background workload and service normal AppKit callbacks.
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.010]];
    }
    NSDictionary *result=@{@"seconds":@(CACurrentMediaTime()-start),@"frames_checked":@(frames),
        @"panes":@(views.count),@"stream_bytes":@(bytes),@"clears":@(cycles),
        @"sampled_peak_mib":@(peak),@"end_mib":@(TAppFootprintMiB())};
    TWriteBenchmarkJSON([NSJSONSerialization dataWithJSONObject:result options:0 error:nil]);
    return 0;
}

static int TRunStreamBenchmark(NSUInteger paneCount) {
    if(paneCount<1||paneCount>16)return 2;
    [TApplication sharedApplication];
    TConfig *config=[TConfig new];
    config.renderer=@"appkit";
    config.scrollback=10000;
    config.unicodeRendering=YES;
    NSMutableArray<TTerminalView *> *panes=[NSMutableArray array];
    NSMutableString *history=[NSMutableString string];
    for(int n=0;n<6000;n++)[history appendFormat:@"line %05d  λ  漢字  🙂  \033[32m+ result\033[0m\r\n",n];
    NSData *seed=[history dataUsingEncoding:NSUTF8StringEncoding];
    for(NSUInteger n=0;n<paneCount;n++){
        TTerminalView *pane=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,840,480) config:config];
        [pane consumeData:seed];
        [pane consumeTestFrame:YES];
        [panes addObject:pane];
    }
    const NSUInteger frames=256;
    double samples[256],echo[256];
    NSUInteger shared=0;
    NSEvent *event=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil characters:@"x" charactersIgnoringModifiers:@"x" isARepeat:NO keyCode:7];
    for(NSUInteger i=0;i<frames;i++)@autoreleasepool{
        TTerminalView *view=panes[(i%64==16?i-8:i)%paneCount];
        if(i%32<4)[view setFrameSize:NSMakeSize(i%64<4?900:840,480)];
        if(i%64==8)[view scrollByLines:200];
        if(i%64==16){
            [view scrollByLines:-200];
            [view consumeData:[@"\033[999;1Happend after resize\r\n" dataUsingEncoding:NSUTF8StringEncoding]];
            if(view.renderSnapshot.historyCount<5000)return 74;
        }
        TRenderSnapshot *before=[view consumeTestFrame:NO];
        NSString *line=[NSString stringWithFormat:@"\033[2;1H\033[K⠋ **Tool %lu** λ漢字🙂\033[3;1H\033[32m+ added\033[0m\033[4;1H\033[31m- removed\033[0m", (unsigned long)i];
        NSData *packet=[line dataUsingEncoding:NSUTF8StringEncoding];
        CFTimeInterval start=CACurrentMediaTime();
        [view consumeData:packet];
        TRenderSnapshot *frame=[view consumeTestFrame:NO];
        samples[i]=(CACurrentMediaTime()-start)*1000;
        if(!frame.isValid)return 71;
        if([frame cellsForRow:0]==[before cellsForRow:0])shared++;
        [view startDiagnosticInputCapture];
        start=CACurrentMediaTime();
        [view keyDown:event];
        NSData *bytes=[view finishDiagnosticInputCapture];
        [view consumeData:bytes];
        TRenderSnapshot *after=[view consumeTestFrame:NO];
        echo[i]=(CACurrentMediaTime()-start)*1000;
        TRenderSnapshot *reference=[view consumeTestFrame:YES];
        if(!bytes.length||!after.isValid||![after.cells isEqual:reference.cells]||
           ![after.underlineStyles isEqual:reference.underlineStyles]||
           after.cursorX!=reference.cursorX||after.cursorY!=reference.cursorY)return 72;
    }
    if(shared<frames/2)return 73;
    NSDictionary *result=@{@"panes":@(paneCount),@"footprint_mib":@(TAppFootprintMiB()),@"frames":@(frames),@"shared_first_rows":@(shared),
        @"stream_p95_ms":@(TPercentile(samples,frames,0.95)),
        @"synthetic_echo_p95_ms":@(TPercentile(echo,frames,0.95))};
    TWriteBenchmarkJSON([NSJSONSerialization dataWithJSONObject:result options:0 error:nil]);
    return 0;
}

static int TRunExperienceBenchmark(NSUInteger requestedFrames,double requestedSeconds) {
    [TApplication sharedApplication];NSUInteger frames=MAX((NSUInteger)30,MIN((NSUInteger)1200,requestedFrames?:240));double sustainedSeconds=MAX(0.5,MIN(30.0,requestedSeconds>0?requestedSeconds:3.0));TConfig *config=[TConfig new];config.scrollback=10000;config.blur=NO;config.glow=config.scanlines=config.vignette=0;config.unicodeRendering=YES;TTerminalView *terminal=[[TTerminalView alloc]initWithFrame:NSMakeRect(0,0,1000,700) config:config];
    NSMutableString *history=[NSMutableString string];for(NSUInteger i=0;i<5000;i++)[history appendFormat:@"frame-%05lu  ascii terminal rendering and scrollback  != -> 0123456789\r\n",(unsigned long)i];[terminal consumeData:[history dataUsingEncoding:NSUTF8StringEncoding]];[terminal scrollByLines:1000];
    NSBitmapImageRep *bitmap=[terminal bitmapImageRepForCachingDisplayInRect:terminal.bounds];if(!bitmap){fputs("could not allocate render benchmark surface\n",stderr);return 2;}double *paint=calloc(frames,sizeof(double)),*interaction=calloc(frames,sizeof(double)),*inputMapping=calloc(frames,sizeof(double)),*echoParse=calloc(frames,sizeof(double)),*inputPaint=calloc(frames,sizeof(double)),*keyToPaint=calloc(frames,sizeof(double));
    [terminal cacheDisplayInRect:terminal.bounds toBitmapImageRep:bitmap];
    NSEvent *keyEvent=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil characters:@"x" charactersIgnoringModifiers:@"x" isARepeat:NO keyCode:7];
    for(NSUInteger i=0;i<frames;i++){@autoreleasepool{NSInteger direction=(i%120)<60?1:-1;CFAbsoluteTime start=CFAbsoluteTimeGetCurrent();[terminal scrollByLines:direction];[terminal cacheDisplayInRect:terminal.bounds toBitmapImageRep:bitmap];paint[i]=(CFAbsoluteTimeGetCurrent()-start)*1000.0;NSString *update=[NSString stringWithFormat:@"\rinteraction-%06lu",(unsigned long)i];start=CFAbsoluteTimeGetCurrent();[terminal consumeData:[update dataUsingEncoding:NSUTF8StringEncoding]];[terminal cacheDisplayInRect:terminal.bounds toBitmapImageRep:bitmap];interaction[i]=(CFAbsoluteTimeGetCurrent()-start)*1000.0;[terminal startDiagnosticInputCapture];uint64_t totalStart=TBenchmarkNanoseconds();[terminal keyDown:keyEvent];NSData *loopback=[terminal finishDiagnosticInputCapture];uint64_t mapped=TBenchmarkNanoseconds();[terminal consumeData:loopback];uint64_t parsed=TBenchmarkNanoseconds();[terminal cacheDisplayInRect:terminal.bounds toBitmapImageRep:bitmap];uint64_t painted=TBenchmarkNanoseconds();inputMapping[i]=(double)(mapped-totalStart)/1e6;echoParse[i]=(double)(parsed-mapped)/1e6;inputPaint[i]=(double)(painted-parsed)/1e6;keyToPaint[i]=(double)(painted-totalStart)/1e6;}}
    NSData *pattern=[@"sustained terminal output λ漢字🙂 \033[38;2;89;194;255mcolor\033[0m 0123456789\r\n" dataUsingEncoding:NSUTF8StringEncoding];NSMutableData *chunk=[NSMutableData dataWithCapacity:65536];while(chunk.length+pattern.length<=65536)[chunk appendData:pattern];struct rusage before={0},after={0};struct rusage_info_v6 energyBefore={0},energyAfter={0};BOOL energySupported=TProcessEnergy(&energyBefore);getrusage(RUSAGE_SELF,&before);CFAbsoluteTime sustainedStart=CFAbsoluteTimeGetCurrent(),deadline=sustainedStart+sustainedSeconds;NSUInteger bytes=0;NSMutableArray<NSNumber *> *windows=[NSMutableArray array];CFAbsoluteTime windowStart=sustainedStart;NSUInteger windowBytes=0;while(CFAbsoluteTimeGetCurrent()<deadline){[terminal consumeData:chunk];bytes+=chunk.length;windowBytes+=chunk.length;CFAbsoluteTime now=CFAbsoluteTimeGetCurrent();if(now-windowStart>=0.25){[windows addObject:@((double)windowBytes/1048576.0/(now-windowStart))];windowStart=now;windowBytes=0;}}CFAbsoluteTime sustainedEnd=CFAbsoluteTimeGetCurrent();getrusage(RUSAGE_SELF,&after);energySupported=energySupported&&TProcessEnergy(&energyAfter)&&energyAfter.ri_energy_nj>=energyBefore.ri_energy_nj;double wall=sustainedEnd-sustainedStart,cpu=TUsageSeconds(after)-TUsageSeconds(before),mean=0,minimum=DBL_MAX,energyJoules=energySupported?(double)(energyAfter.ri_energy_nj-energyBefore.ri_energy_nj)/1e9:0;for(NSNumber *number in windows){mean+=number.doubleValue;minimum=MIN(minimum,number.doubleValue);}if(windows.count)mean/=windows.count;double variance=0;for(NSNumber *number in windows){double delta=number.doubleValue-mean;variance+=delta*delta;}double coefficient=windows.count&&mean>0?sqrt(variance/windows.count)/mean:0;
    double paintP50=TPercentile(paint,frames,0.50),paintP95=TPercentile(paint,frames,0.95),paintP99=TPercentile(paint,frames,0.99),interactionP50=TPercentile(interaction,frames,0.50),interactionP95=TPercentile(interaction,frames,0.95),interactionP99=TPercentile(interaction,frames,0.99),mappingP50=TPercentile(inputMapping,frames,0.50),mappingP95=TPercentile(inputMapping,frames,0.95),mappingP99=TPercentile(inputMapping,frames,0.99),parseP50=TPercentile(echoParse,frames,0.50),parseP95=TPercentile(echoParse,frames,0.95),parseP99=TPercentile(echoParse,frames,0.99),inputPaintP50=TPercentile(inputPaint,frames,0.50),inputPaintP95=TPercentile(inputPaint,frames,0.95),inputPaintP99=TPercentile(inputPaint,frames,0.99),keyP50=TPercentile(keyToPaint,frames,0.50),keyP95=TPercentile(keyToPaint,frames,0.95),keyP99=TPercentile(keyToPaint,frames,0.99);NSUInteger missed60=0,missed120=0,missed240=0;for(NSUInteger i=0;i<frames;i++){if(paint[i]>16.667)missed60++;if(paint[i]>8.333)missed120++;if(paint[i]>4.167)missed240++;}free(paint);free(interaction);free(inputMapping);free(echoParse);free(inputPaint);free(keyToPaint);
    NSDictionary *rendererComparison=@{@"methodology":@"identical 1000x700 Unicode/ANSI viewport, full-row scroll damage, eight warmup frames, and equal measured frame counts; AppKit work is snapshot plus offscreen CoreText paint, Metal work is snapshot plus CPU encoding plus GPU execution; display wait is reported separately",@"appkit":TRunEquivalentRendererCase(@"appkit",frames),@"metal":TRunEquivalentRendererCase(@"metal",frames)};NSDictionary *result=@{@"schema_version":@5,@"engine":@"Termatica Core/AppKit",@"methodology":@{@"paint":@"warmed offscreen full-surface AppKit cacheDisplay of an ASCII terminal viewport after one-line scroll",@"key_to_paint":@"synthetic NSEvent through Termatica input mapping, looped back as immediate PTY echo, parsed and painted to a full-surface AppKit bitmap; software lower bound, not physical key-to-photon",@"energy":@"macOS process-attributed ri_energy_nj during sustained Unicode/ANSI parsing; excludes display and whole-system energy"},@"frames":@(frames),@"paint_ms":@{@"p50":@(paintP50),@"p95":@(paintP95),@"p99":@(paintP99),@"over_60hz_budget":@(missed60),@"over_120hz_budget":@(missed120),@"over_240hz_budget":@(missed240)},@"parse_to_paint_ms":@{@"p50":@(interactionP50),@"p95":@(interactionP95),@"p99":@(interactionP99)},@"input_latency_stage_ms":@{@"event_mapping":@{@"p50":@(mappingP50),@"p95":@(mappingP95),@"p99":@(mappingP99)},@"echo_parse":@{@"p50":@(parseP50),@"p95":@(parseP95),@"p99":@(parseP99)},@"appkit_paint":@{@"p50":@(inputPaintP50),@"p95":@(inputPaintP95),@"p99":@(inputPaintP99)}},@"key_to_paint_lower_bound_ms":@{@"p50":@(keyP50),@"p95":@(keyP95),@"p99":@(keyP99)},@"process_energy":@{@"supported":@(energySupported),@"joules":@(energyJoules),@"average_watts":@(wall>0?energyJoules/wall:0),@"joules_per_gib":@(bytes?energyJoules/((double)bytes/1073741824.0):0)},@"sustained":@{@"wall_seconds":@(wall),@"bytes":@(bytes),@"mib_per_second":@((double)bytes/1048576.0/wall),@"minimum_250ms_window_mib_per_second":@(minimum==DBL_MAX?0:minimum),@"window_coefficient_of_variation":@(coefficient),@"cpu_seconds":@(cpu),@"cpu_seconds_per_wall_second":@(cpu/wall)},@"renderer_comparison":rendererComparison};
    NSData *json=[NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:nil];TWriteBenchmarkJSON(json);return 0;
}
#endif

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        TProcessStartedAt = CFAbsoluteTimeGetCurrent();
        NSString *invoked=[NSString stringWithUTF8String:argv[0]].lastPathComponent;
#if TERMATICA_BENCHMARKS
        if(argc>1&&!strcmp(argv[1],"--terminal-self-test"))return TRunTerminalSelfTest();
        if(argc>1&&!strcmp(argv[1],"--renderer-self-test"))return TRunRendererSelfTest();
        if(argc>1&&!strcmp(argv[1],"--renderer-switch-self-test"))return TRunRendererSwitchSelfTest();
        if(argc>1&&!strcmp(argv[1],"--renderer-parity-self-test"))return TRunRendererParityCorpus();
        if(argc>1&&!strcmp(argv[1],"--renderer-cache-self-test"))return TRunRendererCacheSelfTest();
        if(argc>1&&!strcmp(argv[1],"--renderer-scheduler-self-test"))return TRunRendererSchedulerSelfTest();
        if(argc>1&&!strcmp(argv[1],"--renderer-reliability-self-test"))return TRunRendererReliabilitySelfTest();
        if(argc>1&&!strcmp(argv[1],"--phase6-field-self-test"))return TRunPhase6FieldSelfTest();
        if(argc>1&&!strcmp(argv[1],"--phase7-production-self-test"))return TRunPhase7ProductionSelfTest();
        if(argc>1&&!strcmp(argv[1],"--phase8-recovery-self-test"))return TRunPhase8RecoverySelfTest();
        if(argc>1&&!strcmp(argv[1],"--phase9-field-self-test"))return TRunPhase9FieldQualificationSelfTest();
        if(argc>1&&!strcmp(argv[1],"--phase10-campaign-self-test"))return TRunPhase10CampaignSelfTest();
        if(argc>1&&!strcmp(argv[1],"--tui-compat-self-test"))return TRunTUICompatibilitySelfTest();
        if(argc>1&&!strcmp(argv[1],"--config-watcher-self-test"))return TRunConfigWatcherSelfTest();
        if(argc>1&&!strcmp(argv[1],"--app-control-campaign"))return TRunAppControlCampaign(argc>2?(NSUInteger)strtoull(argv[2],NULL,10):500,argc>3?strtoull(argv[3],NULL,0):0);
        if(argc>1&&!strcmp(argv[1],"--phase5-soak"))return TRunPhase5Soak(argc>2?strtod(argv[2],NULL):1800);
        if(argc>1&&!strcmp(argv[1],"--benchmark-metal"))return TRunMetalBenchmark(argc>2?(NSUInteger)strtoull(argv[2],NULL,10):240);
        if(argc>1&&!strcmp(argv[1],"--decoder-self-test"))return TRunDecoderSelfTest();
        if(argc>1&&!strcmp(argv[1],"--benchmark-decoder"))return TRunDecoderBenchmark(argc>2?(NSUInteger)strtoull(argv[2],NULL,10):33554432);
        if(argc>1&&!strcmp(argv[1],"--benchmark-core"))return TRunCoreBenchmark(argc>2?(NSUInteger)strtoull(argv[2],NULL,10):33554432);
        if(argc==3&&!strcmp(argv[1],"--benchmark-key"))return TRunKeyBenchmark(@(argv[2]));
        if(argc>1&&!strcmp(argv[1],"--session-soak"))return TRunSessionSoak(argc>2?strtod(argv[2],NULL):1800);
        if(argc>1&&!strcmp(argv[1],"--benchmark-stream"))return TRunStreamBenchmark(argc>2?strtoul(argv[2],NULL,10):4);
        if(argc>1&&!strcmp(argv[1],"--benchmark-experience"))return TRunExperienceBenchmark(argc>2?(NSUInteger)strtoull(argv[2],NULL,10):240,argc>3?strtod(argv[3],NULL):3.0);
#endif
        if(argc==1&&([invoked isEqual:@"termatica"]||[invoked isEqual:@"t"]))return TRunCLI(argc,argv);
        if(argc>1)return TRunCLI(argc,argv);
        TConfig *initial=[TConfig new];
        TInstallConfiguredPlugins(initial,YES);
        {
            struct winsize grid={.ws_row=24,.ws_col=80};
            if(initial.hyprlandLayout){
                NSFont *font=[NSFont fontWithName:initial.fontName size:initial.fontSize]?:[NSFont monospacedSystemFontOfSize:initial.fontSize weight:NSFontWeightRegular];
                CGFloat w=ceil([@"M" sizeWithAttributes:@{NSFontAttributeName:font}].width);
                CGFloat h=ceil(font.ascender-font.descender+font.leading+2);
                grid.ws_col=MAX(2,floor((initial->initialWindowWidth-2*initial.padding)/MAX(1,w)));
                grid.ws_row=MAX(2,floor((initial->initialWindowHeight-2*initial.padding)/MAX(1,h)));
            }
            TLaunchingConfig=initial;
            TLaunchingChild=TSpawnShell(initial,nil,&TLaunchingMaster,grid);
            TLog(@"initial PTY launched");
        }
        TApplication *app=TApplication.sharedApplication;
        TAppDelegate *delegate=[TAppDelegate new];
        delegate.config=initial;
        app.delegate=delegate;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        [app activateIgnoringOtherApps:YES];
        [app run];
    }
    return 0;
}
