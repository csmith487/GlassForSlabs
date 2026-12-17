//
//  ZBCustomStore.m
//  直板也要玻璃 —— 自定义应用通用配置引擎（2.2 自助添加应用）
//
//  用户自填：名称 / Bundle ID / 配置文件相对路径 / 格式（plist|json）/
//  键路径（点分隔）/ 值类型（bool|string|number）/ 开启值 / 关闭值 / 是否锁定文件。
//  引擎用 ZBBackend 定位目标 App 容器并申请访问，解析为可变字典后按 keyPath 写入；
//  首次修改前把原文件完整备份到 Documents/Backups/Custom/，还原即解冻 + 写回备份
//  （原文件不存在时记录 .absent 标记，还原时删除目标文件）。
//  路径安全：拒绝绝对路径与任何 ".." / "." / 空路径段，目标必须落在容器内。
//

#import "ZBStores.h"
#import "ZBBackend.h"

#pragma mark - 定义校验

static NSString *ZBCStr(NSDictionary *def, NSString *key) {
    id v = def[key];
    if (![v isKindOfClass:NSString.class]) return nil;
    NSString *s = [(NSString *)v stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return s.length ? s : nil;
}

/// 校验定义并拆出字段；失败返回错误文案，成功返回 nil。
static NSString *ZBCValidate(NSDictionary *def, NSString **bundleOut, NSString **relOut,
                             NSString **formatOut, NSArray<NSString *> **keyPathOut,
                             NSString **typeOut) {
    NSString *bundle = ZBCStr(def, @"bundleID");
    NSString *rel = ZBCStr(def, @"relativePath");
    NSString *format = [ZBCStr(def, @"format") lowercaseString];
    NSString *keyPath = ZBCStr(def, @"keyPath");
    NSString *type = [ZBCStr(def, @"valueType") lowercaseString];
    if (!bundle) return @"Bundle ID 不能为空";
    NSCharacterSet *bundleOK = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-"];
    if ([bundle rangeOfCharacterFromSet:bundleOK.invertedSet].location != NSNotFound ||
        [bundle hasPrefix:@"."] || [bundle hasSuffix:@"."] || [bundle containsString:@".."]) {
        return @"Bundle ID 格式不正确（只能包含字母、数字、点和连字符）";
    }
    if (!rel) return @"配置文件路径不能为空";
    if ([rel hasPrefix:@"/"] || [rel hasPrefix:@"~"]) return @"配置文件路径必须是相对路径（不要以 / 开头）";
    for (NSString *seg in [rel componentsSeparatedByString:@"/"]) {
        if (seg.length == 0 || [seg isEqualToString:@".."] || [seg isEqualToString:@"."]) {
            return @"配置文件路径不合法（不能包含 .. 或空路径段）";
        }
    }
    if (![format isEqualToString:@"plist"] && ![format isEqualToString:@"json"]) {
        return @"格式只能是 plist 或 json";
    }
    if (!keyPath) return @"键路径不能为空";
    NSArray<NSString *> *parts = [keyPath componentsSeparatedByString:@"."];
    for (NSString *p in parts) {
        if (p.length == 0) return @"键路径不合法（点分隔的每一段都不能为空）";
    }
    if (![type isEqualToString:@"bool"] && ![type isEqualToString:@"string"] &&
        ![type isEqualToString:@"number"]) {
        return @"值类型只能是布尔 / 字符串 / 数字";
    }
    if (bundleOut) *bundleOut = bundle;
    if (relOut) *relOut = rel;
    if (formatOut) *formatOut = format;
    if (keyPathOut) *keyPathOut = parts;
    if (typeOut) *typeOut = type;
    return nil;
}

#pragma mark - 值转换与比较

/// 把用户填写的字符串值按类型转成要写入的对象；无法解析返回 nil。
static id ZBCValueFromString(NSString *raw, NSString *type) {
    if (!raw) return nil;
    if ([type isEqualToString:@"string"]) return raw;
    NSString *s = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([type isEqualToString:@"bool"]) {
        NSString *low = s.lowercaseString;
        if ([low isEqualToString:@"true"] || [low isEqualToString:@"1"] || [low isEqualToString:@"yes"]) return @YES;
        if ([low isEqualToString:@"false"] || [low isEqualToString:@"0"] || [low isEqualToString:@"no"]) return @NO;
        return nil;
    }
    // number：整数优先，避免 1 被写成 1.0
    NSScanner *sc = [NSScanner scannerWithString:s];
    long long ll = 0;
    if ([sc scanLongLong:&ll] && sc.isAtEnd) return @(ll);
    sc = [NSScanner scannerWithString:s];
    double d = 0;
    if ([sc scanDouble:&d] && sc.isAtEnd) return @(d);
    return nil;
}

/// 当前值与开启值是否相等（容忍目标 App 把布尔/数字存成字符串的情况）。
static BOOL ZBCValueEquals(id current, id target, NSString *type) {
    if (!current || !target) return NO;
    if ([type isEqualToString:@"bool"]) {
        BOOL cur;
        if ([current isKindOfClass:NSNumber.class]) cur = [(NSNumber *)current boolValue];
        else if ([current isKindOfClass:NSString.class]) {
            id coerced = ZBCValueFromString((NSString *)current, @"bool");
            if (!coerced) return NO;
            cur = [(NSNumber *)coerced boolValue];
        } else return NO;
        return cur == [(NSNumber *)target boolValue];
    }
    if ([type isEqualToString:@"number"]) {
        double cur;
        if ([current isKindOfClass:NSNumber.class]) cur = [(NSNumber *)current doubleValue];
        else if ([current isKindOfClass:NSString.class]) {
            id coerced = ZBCValueFromString((NSString *)current, @"number");
            if (!coerced) return NO;
            cur = [(NSNumber *)coerced doubleValue];
        } else return NO;
        return fabs(cur - [(NSNumber *)target doubleValue]) < 1e-9;
    }
    return [current isKindOfClass:NSString.class] && [(NSString *)current isEqualToString:(NSString *)target];
}

static NSString *ZBCDescribeValue(id v) {
    if (!v) return @"（不存在）";
    if ([v isKindOfClass:NSString.class]) return [NSString stringWithFormat:@"\"%@\"", v];
    if ([v isKindOfClass:NSNumber.class]) return [(NSNumber *)v stringValue];
    return [NSString stringWithFormat:@"<%@>", NSStringFromClass([v class])];
}

#pragma mark - 字典读写

static id ZBCGetPath(NSDictionary *root, NSArray<NSString *> *path) {
    id cur = root;
    for (NSString *k in path) {
        if (![cur isKindOfClass:NSDictionary.class]) return nil;
        cur = ((NSDictionary *)cur)[k];
        if (!cur) return nil;
    }
    return cur;
}

/// 按 keyPath 写入，缺失的中间字典自动创建；中间段已存在但不是字典时返回 NO（不覆盖原数据）。
static BOOL ZBCSetPath(NSMutableDictionary *root, NSArray<NSString *> *path, id value) {
    NSMutableDictionary *cur = root;
    for (NSUInteger i = 0; i + 1 < path.count; i++) {
        NSString *k = path[i];
        id child = cur[k];
        if (!child) {
            NSMutableDictionary *next = [NSMutableDictionary dictionary];
            cur[k] = next;
            cur = next;
        } else if ([child isKindOfClass:NSMutableDictionary.class]) {
            cur = child;
        } else if ([child isKindOfClass:NSDictionary.class]) {
            NSMutableDictionary *next = [child mutableCopy];
            cur[k] = next;
            cur = next;
        } else {
            return NO;
        }
    }
    cur[path.lastObject] = value;
    return YES;
}

/// 解析配置文件为可变字典；文件不存在返回空字典并置 *existed=NO；解析失败返回 nil。
static NSMutableDictionary *ZBCParse(NSData *data, NSString *format, NSPropertyListFormat *fmtOut, NSError **err) {
    if ([format isEqualToString:@"json"]) {
        id obj = [NSJSONSerialization JSONObjectWithData:data
                                                 options:NSJSONReadingMutableContainers
                                                   error:err];
        return [obj isKindOfClass:NSMutableDictionary.class] ? obj : nil;
    }
    NSPropertyListFormat fmt = NSPropertyListBinaryFormat_v1_0;
    id obj = [NSPropertyListSerialization propertyListWithData:data
                                                       options:NSPropertyListMutableContainersAndLeaves
                                                        format:&fmt
                                                         error:err];
    if (fmtOut) *fmtOut = fmt;
    return [obj isKindOfClass:NSMutableDictionary.class] ? obj : nil;
}

static NSData *ZBCEncode(NSDictionary *root, NSString *format, NSPropertyListFormat fmt, NSError **err) {
    if ([format isEqualToString:@"json"]) {
        return [NSJSONSerialization dataWithJSONObject:root
                                               options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                 error:err];
    }
    NSPropertyListFormat out = (fmt == NSPropertyListOpenStepFormat) ? NSPropertyListBinaryFormat_v1_0 : fmt;
    NSData *d = [NSPropertyListSerialization dataWithPropertyList:root format:out options:0 error:err];
    if (!d) d = [NSPropertyListSerialization dataWithPropertyList:root
                                                          format:NSPropertyListBinaryFormat_v1_0
                                                         options:0 error:err];
    return d;
}

#pragma mark - 备份

static NSString *ZBCBackupBase(NSString *bundle, NSString *rel, NSString *keyPath) {
    NSString *identity = [NSString stringWithFormat:@"%@|%@|%@", bundle, rel, keyPath];
    NSString *md5 = ZBMD5Hex([identity dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data]);
    return [ZBBackupDir(@"Custom") stringByAppendingPathComponent:md5];
}

/// 首次修改前备份原文件；已有备份则不覆盖（保留真正的原始状态）。
static BOOL ZBCBackupOnce(NSString *target, NSString *base, NSMutableString *log) {
    NSString *bak = [base stringByAppendingPathExtension:@"bak"];
    NSString *absent = [base stringByAppendingPathExtension:@"absent"];
    NSFileManager *fm = NSFileManager.defaultManager;
    if ([fm fileExistsAtPath:bak] || [fm fileExistsAtPath:absent]) return YES;
    if (ZBFileExists(target)) {
        NSError *err = nil;
        NSData *data = ZBReadData(target, &err);
        if (!data) {
            [log appendFormat:@"备份读取失败：%@\n", ZBErrText(err)];
            return NO;
        }
        if (![data writeToFile:bak atomically:YES]) {
            [log appendString:@"备份写入失败，已取消修改\n"];
            return NO;
        }
        [log appendFormat:@"已备份原文件（%lu 字节）\n", (unsigned long)data.length];
    } else {
        [NSData.data writeToFile:absent atomically:YES];
        [log appendString:@"原文件不存在，已记录还原标记\n"];
    }
    return YES;
}

#pragma mark - 容器定位

/// 定位容器 + 申请访问；成功返回目标文件完整路径，句柄收集到 tokens 供调用方释放。
static NSString *ZBCLocate(NSString *bundle, NSString *rel, NSMutableString *log,
                           NSMutableArray<NSNumber *> *tokens, NSString **containerOut) {
    ZBBackend *be = ZBBackend.shared;
    NSString *container = [be containerForBundle:bundle log:log];
    if (!container) return nil;
    if (containerOut) *containerOut = container;
    NSString *target = [container stringByAppendingPathComponent:rel];
    // 纵深防御：标准化后仍须位于容器内
    NSString *normTarget = ZBNormalizePath(target);
    NSString *normContainer = ZBNormalizePath(container);
    if (![normTarget hasPrefix:[normContainer stringByAppendingString:@"/"]]) {
        [log appendString:@"目标路径越出应用容器，已拒绝\n"];
        return nil;
    }
    for (NSString *p in @[container, target.stringByDeletingLastPathComponent, target]) {
        int64_t t = [be grantAccess:p];
        if (t >= 0) [tokens addObject:@(t)];
    }
    return target;
}

static void ZBCRelease(NSArray<NSNumber *> *tokens) {
    for (NSNumber *t in tokens) [ZBBackend.shared releaseAccess:t.longLongValue];
}

@implementation ZBCustomStore

+ (ZBResult *)inspectDefinition:(NSDictionary *)definition log:(NSMutableString *)log {
    NSString *bundle = nil, *rel = nil, *format = nil, *type = nil;
    NSArray<NSString *> *keyPath = nil;
    NSString *invalid = ZBCValidate(definition, &bundle, &rel, &format, &keyPath, &type);
    if (invalid) return ZBRes(NO, invalid, log, @{});
    id onValue = ZBCValueFromString(ZBCStr(definition, @"onValue"), type);
    if (!onValue) return ZBRes(NO, @"开启值与值类型不匹配，请编辑该自定义应用", log, @{});

    NSMutableArray<NSNumber *> *tokens = [NSMutableArray array];
    NSString *target = ZBCLocate(bundle, rel, log, tokens, nil);
    if (!target) {
        ZBCRelease(tokens);
        return ZBRes(NO, [NSString stringWithFormat:@"未找到 %@ 的数据容器（应用未安装或沙盒访问被拒）", bundle], log, @{});
    }
    ZBResult *result = nil;
    if (!ZBFileExists(target)) {
        [log appendFormat:@"目标文件不存在：%@\n", rel];
        result = ZBRes(YES, @"当前状态：未开启（配置文件不存在）", log, @{@"enabled": @NO});
    } else {
        NSError *err = nil;
        NSData *data = ZBReadData(target, &err);
        NSMutableDictionary *root = data ? ZBCParse(data, format, NULL, &err) : nil;
        if (!root) {
            result = ZBRes(NO, [NSString stringWithFormat:@"配置文件解析失败：%@", ZBErrText(err)], log, @{});
        } else {
            id current = ZBCGetPath(root, keyPath);
            BOOL enabled = ZBCValueEquals(current, onValue, type);
            [log appendFormat:@"键 %@ 当前值：%@，开启值：%@，文件锁定：%@\n",
                [keyPath componentsJoinedByString:@"."], ZBCDescribeValue(current),
                ZBCDescribeValue(onValue), ZBIsFrozen(target) ? @"是" : @"否"];
            result = ZBRes(YES, enabled ? @"当前状态：已开启" : @"当前状态：未开启",
                           log, @{@"enabled": @(enabled)});
        }
    }
    ZBCRelease(tokens);
    return result;
}

+ (ZBResult *)setEnabled:(BOOL)enabled definition:(NSDictionary *)definition log:(NSMutableString *)log {
    NSString *bundle = nil, *rel = nil, *format = nil, *type = nil;
    NSArray<NSString *> *keyPath = nil;
    NSString *invalid = ZBCValidate(definition, &bundle, &rel, &format, &keyPath, &type);
    if (invalid) return ZBRes(NO, invalid, log, @{});
    id value = ZBCValueFromString(ZBCStr(definition, enabled ? @"onValue" : @"offValue"), type);
    if (!value) return ZBRes(NO, enabled ? @"开启值与值类型不匹配，请编辑该自定义应用"
                                          : @"关闭值与值类型不匹配，请编辑该自定义应用", log, @{});
    BOOL freeze = [definition[@"freeze"] isKindOfClass:NSNumber.class] &&
                  [(NSNumber *)definition[@"freeze"] boolValue];

    NSMutableArray<NSNumber *> *tokens = [NSMutableArray array];
    NSString *target = ZBCLocate(bundle, rel, log, tokens, nil);
    if (!target) {
        ZBCRelease(tokens);
        return ZBRes(NO, [NSString stringWithFormat:@"未找到 %@ 的数据容器（应用未安装或沙盒访问被拒）", bundle], log, @{});
    }
    ZBResult *result = nil;
    NSString *base = ZBCBackupBase(bundle, rel, [keyPath componentsJoinedByString:@"."]);
    if (!ZBCBackupOnce(target, base, log)) {
        result = ZBRes(NO, @"备份失败，已取消修改", log, @{});
        ZBCRelease(tokens);
        return result;
    }

    NSError *err = nil;
    NSMutableDictionary *root = [NSMutableDictionary dictionary];
    NSPropertyListFormat fmt = NSPropertyListBinaryFormat_v1_0;
    BOOL existed = ZBFileExists(target);
    if (existed) {
        NSData *data = ZBReadData(target, &err);
        root = data ? ZBCParse(data, format, &fmt, &err) : nil;
        if (!root) {
            result = ZBRes(NO, [NSString stringWithFormat:@"配置文件解析失败，未做修改：%@", ZBErrText(err)], log, @{});
            ZBCRelease(tokens);
            return result;
        }
    }
    if (!ZBCSetPath(root, keyPath, value)) {
        result = ZBRes(NO, @"键路径中间段已有非字典数据，为避免覆盖已取消写入", log, @{});
        ZBCRelease(tokens);
        return result;
    }
    NSData *out = ZBCEncode(root, format, fmt, &err);
    if (!out) {
        result = ZBRes(NO, [NSString stringWithFormat:@"配置编码失败：%@", ZBErrText(err)], log, @{});
        ZBCRelease(tokens);
        return result;
    }
    NSString *dir = target.stringByDeletingLastPathComponent;
    if (!ZBIsDirectory(dir)) {
        [NSFileManager.defaultManager createDirectoryAtPath:dir
                                withIntermediateDirectories:YES attributes:nil error:nil];
    }
    if (ZBIsFrozen(target)) ZBSetFrozen(target, NO);
    if (!ZBWritePreserve(target, out, &err)) {
        result = ZBRes(NO, [NSString stringWithFormat:@"写入失败：%@", ZBErrText(err)], log, @{});
        ZBCRelease(tokens);
        return result;
    }
    // 锁定只在开启时生效，防止目标 App 把开启值写回；关闭时保持可写。
    if (enabled && freeze) {
        BOOL froze = ZBSetFrozen(target, YES);
        [log appendFormat:@"文件锁定：%@\n", froze ? @"已锁定" : @"锁定失败（不影响写入）"];
    }
    [log appendFormat:@"已写入 %@ = %@（%@）\n", [keyPath componentsJoinedByString:@"."],
        ZBCDescribeValue(value), rel];
    result = ZBRes(YES, enabled ? @"已开启，请重新打开目标应用查看效果" : @"已关闭，请重新打开目标应用",
                   log, @{@"enabled": @(enabled)});
    ZBCRelease(tokens);
    return result;
}

+ (ZBResult *)restoreDefinition:(NSDictionary *)definition log:(NSMutableString *)log {
    NSString *bundle = nil, *rel = nil, *format = nil, *type = nil;
    NSArray<NSString *> *keyPath = nil;
    NSString *invalid = ZBCValidate(definition, &bundle, &rel, &format, &keyPath, &type);
    if (invalid) return ZBRes(NO, invalid, log, @{});

    NSMutableArray<NSNumber *> *tokens = [NSMutableArray array];
    NSString *target = ZBCLocate(bundle, rel, log, tokens, nil);
    if (!target) {
        ZBCRelease(tokens);
        return ZBRes(NO, [NSString stringWithFormat:@"未找到 %@ 的数据容器（应用未安装或沙盒访问被拒）", bundle], log, @{});
    }
    NSString *base = ZBCBackupBase(bundle, rel, [keyPath componentsJoinedByString:@"."]);
    NSString *bak = [base stringByAppendingPathExtension:@"bak"];
    NSString *absent = [base stringByAppendingPathExtension:@"absent"];
    NSFileManager *fm = NSFileManager.defaultManager;
    ZBResult *result = nil;
    if (ZBIsFrozen(target)) ZBSetFrozen(target, NO);
    if ([fm fileExistsAtPath:bak]) {
        NSError *err = nil;
        NSData *data = [NSData dataWithContentsOfFile:bak];
        if (data && ZBWritePreserve(target, data, &err)) {
            [log appendFormat:@"已写回原始备份（%lu 字节）\n", (unsigned long)data.length];
            result = ZBRes(YES, @"已还原为首次修改前的原始配置", log, @{@"enabled": @NO});
        } else {
            result = ZBRes(NO, [NSString stringWithFormat:@"还原写入失败：%@", ZBErrText(err)], log, @{});
        }
    } else if ([fm fileExistsAtPath:absent]) {
        NSError *err = nil;
        if (!ZBFileExists(target) || [fm removeItemAtPath:target error:&err]) {
            [log appendString:@"原文件本不存在，已删除我们创建的配置文件\n"];
            result = ZBRes(YES, @"已还原（原配置文件不存在，已删除）", log, @{@"enabled": @NO});
        } else {
            result = ZBRes(NO, [NSString stringWithFormat:@"还原删除失败：%@", ZBErrText(err)], log, @{});
        }
    } else {
        result = ZBRes(NO, @"没有找到备份（可能从未通过本工具修改过）", log, @{});
    }
    ZBCRelease(tokens);
    return result;
}

@end
