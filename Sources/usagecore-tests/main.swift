import Foundation

// 手動註冊(無 XCTest runtime 探索可用)。新增測試方法時記得加進對應清單。

let checkerFetch = CheckerFetchTests()
runSuite("CheckerFetchTests", [
    ("testSessionIsEphemeralCookielessUncachedAndRefusesRedirects", checkerFetch.testSessionIsEphemeralCookielessUncachedAndRefusesRedirects),
    ("testBodyCapRejectsAboveLimitAndKeepsExactLimit", checkerFetch.testBodyCapRejectsAboveLimitAndKeepsExactLimit),
    ("testCappedFileRejectsMissingDirectoryAndOversized", checkerFetch.testCappedFileRejectsMissingDirectoryAndOversized),
])

let iso = ISO8601Tests()
runSuite("ISO8601Tests", [
    ("testParseVariants", iso.testParseVariants),
    ("testStrictParseRequiresFullConsumption", iso.testStrictParseRequiresFullConsumption),
    ("testStrictParseRejectsSemanticallyInvalidComponents", iso.testStrictParseRejectsSemanticallyInvalidComponents),
    ("testSharedFormatterHelpersMatchFreshFormatters", iso.testSharedFormatterHelpersMatchFreshFormatters),
])

let scanner = JSONLScannerTests()
runSuite("JSONLScannerTests", [
    ("testChunkBoundaryScanPreservesOffsetsAndLines", scanner.testChunkBoundaryScanPreservesOffsetsAndLines),
])

let cursorAvailability = CursorIdeAvailabilityTests()
runSuite("CursorIdeAvailabilityTests", [
    ("testContainsFileBoundaryCases", cursorAvailability.testContainsFileBoundaryCases),
    ("testContainsFileEquivalentAcrossTreesAndHiddenModes", cursorAvailability.testContainsFileEquivalentAcrossTreesAndHiddenModes),
    ("testDetectAvailabilityPreservesOldOutputs", cursorAvailability.testDetectAvailabilityPreservesOldOutputs),
    ("testUnreadableSiblingDoesNotStopSearch", cursorAvailability.testUnreadableSiblingDoesNotStopSearch),
])

let usageCLIJSON = UsageCLIJSONTests()
runSuite("UsageCLIJSONTests", [
    ("testSchema1RedactionAndShape", usageCLIJSON.testSchema1RedactionAndShape),
    ("testEmptyDashboardEncodes", usageCLIJSON.testEmptyDashboardEncodes),
    ("testExpiredWeeklyFallsBackToLiveFiveHour", usageCLIJSON.testExpiredWeeklyFallsBackToLiveFiveHour),
    ("testNonFinitePercentEncodesNullUsedPercent", usageCLIJSON.testNonFinitePercentEncodesNullUsedPercent),
    ("testUnknownConfidenceEncodesNullPercent", usageCLIJSON.testUnknownConfidenceEncodesNullPercent),
    ("testCLIHidesFiveHourTheSourceDoesNotProvide", usageCLIJSON.testCLIHidesFiveHourTheSourceDoesNotProvide),
    ("testCLIReadsClaudeModelScopedWeekly", usageCLIJSON.testCLIReadsClaudeModelScopedWeekly),
    ("testCLIPrefersHigherScopedOverLiveRoot", usageCLIJSON.testCLIPrefersHigherScopedOverLiveRoot),
    ("testCLIReadsAntigravityQuotaBuckets", usageCLIJSON.testCLIReadsAntigravityQuotaBuckets),
    ("testWindowLabelWeekly", usageCLIJSON.testWindowLabelWeekly),
    ("testWindowLabelMonthForMonthlyOnlyProvider", usageCLIJSON.testWindowLabelMonthForMonthlyOnlyProvider),
    ("testStaleReadingHasStaleKind", usageCLIJSON.testStaleReadingHasStaleKind),
    ("testL0KindRule", usageCLIJSON.testL0KindRule),
    ("testFamilyPrefersPeriodWindowOverAnotherRowsFiveHour", usageCLIJSON.testFamilyPrefersPeriodWindowOverAnotherRowsFiveHour),
    ("testFamilyFallsBackToHighestFiveHour", usageCLIJSON.testFamilyFallsBackToHighestFiveHour),
    ("testPriorUtcDayZerosTokenTotals", usageCLIJSON.testPriorUtcDayZerosTokenTotals),
    ("testScopedLimitResolvesForEnabledRootId", usageCLIJSON.testScopedLimitResolvesForEnabledRootId),
    ("testScopedLimitPrefersLiveSiblingOverExpired", usageCLIJSON.testScopedLimitPrefersLiveSiblingOverExpired),
    ("testSkipsFiveHourMeterForGrokWeeklyOnly", usageCLIJSON.testSkipsFiveHourMeterForGrokWeeklyOnly),
])

let trends = TrendsDataTests()
runSuite("TrendsDataTests", [
    ("testDailyBucketsAggregateByLocalDay", trends.testDailyBucketsAggregateByLocalDay),
    ("testUsageStreakCurrentAndLongest", trends.testUsageStreakCurrentAndLongest),
    ("testDailyBucketsTopProjectModelAndCost", trends.testDailyBucketsTopProjectModelAndCost),
])

let unpricedCacheShare = UnpricedCacheShareTests()
runSuite("UnpricedCacheShareTests", [
    ("testSummationAndInvariant", unpricedCacheShare.testSummationAndInvariant),
    ("testCodableMissingCacheKeyDefaultsToZero", unpricedCacheShare.testCodableMissingCacheKeyDefaultsToZero),
    ("testPricingTracksUnknownCacheReadsOnly", unpricedCacheShare.testPricingTracksUnknownCacheReadsOnly),
    ("testPercentFormatterEdges", unpricedCacheShare.testPercentFormatterEdges),
    ("testCaptionsClampAndHideZero", unpricedCacheShare.testCaptionsClampAndHideZero),
])

let scheduled = ScheduledReportTests()
runSuite("ScheduledReportTests", [
    ("testPlistXMLContentAndEscaping", scheduled.testPlistXMLContentAndEscaping),
])

let claude = ClaudeCodeAdapterTests()
runSuite("ClaudeCodeAdapterTests", [
    ("testParsesFixture", claude.testParsesFixture),
    ("testUsageSpeedNormalizedAndPreserved", claude.testUsageSpeedNormalizedAndPreserved),
    ("testStatuslinePayloadYieldsOfficialRateLimits", claude.testStatuslinePayloadYieldsOfficialRateLimits),
    ("testHookFrozenSchemaFixtureDecodes", claude.testHookFrozenSchemaFixtureDecodes),
    ("testIncrementalScanDoesNotDuplicate", claude.testIncrementalScanDoesNotDuplicate),
    ("testDetectAvailabilityRechecksInjectedRootAfterCreation", claude.testDetectAvailabilityRechecksInjectedRootAfterCreation),
    ("testStatuslinePerWindowFreshestComposition", claude.testStatuslinePerWindowFreshestComposition),
    ("testStatuslineSplitReadingsEndToEndNoCrossPollution", claude.testStatuslineSplitReadingsEndToEndNoCrossPollution),
    ("testPlanLabelMappingPriority", claude.testPlanLabelMappingPriority),
    ("testPlanOnlyReadingEmittedFromConfigFixture", claude.testPlanOnlyReadingEmittedFromConfigFixture),
    ("testReportedLimitCapabilityDeclaration", claude.testReportedLimitCapabilityDeclaration),
])

// 同一則 Claude 訊息的重複行只算一筆(第一行勝出)。改寫自 main 的 #172;Full Reindex 的部分隨該功能移除。
let claudeReindexDedupe = ClaudeReindexDedupeTests()
runSuite("ClaudeReindexDedupeTests", [
    ("testDistinctRequestsOfOneMessageStayDistinct", claudeReindexDedupe.testDistinctRequestsOfOneMessageStayDistinct),
    ("testRootListedTwiceCountsOnce", claudeReindexDedupe.testRootListedTwiceCountsOnce),
    ("testEmptyFilesAndBrokenLines", claudeReindexDedupe.testEmptyFilesAndBrokenLines),
    ("testRepeatedLineDoesNotReviveAnExpiredMessage", claudeReindexDedupe.testRepeatedLineDoesNotReviveAnExpiredMessage),
    ("testIncrementalLedgerContentIsUnaffected", claudeReindexDedupe.testIncrementalLedgerContentIsUnaffected),
])

let codex = CodexAdapterTests()
runSuite("CodexAdapterTests", [
    ("testParsesTotalsDeltasAndRateLimits", codex.testParsesTotalsDeltasAndRateLimits),
    ("testIncrementalPreservesContext", codex.testIncrementalPreservesContext),
    ("testCodexClassifiesWindowsByDurationThroughRefresh", codex.testCodexClassifiesWindowsByDurationThroughRefresh),
])

let grok = GrokCodeAdapterTests()
runSuite("GrokCodeAdapterTests", [
    ("testParsesGrowthCompactionModelAndProject", grok.testParsesGrowthCompactionModelAndProject),
    ("testCompactionRegressionEmitsNoNegativeOrZero", grok.testCompactionRegressionEmitsNoNegativeOrZero),
    ("testIncrementalEmitsOnlyNewDelta", grok.testIncrementalEmitsOnlyNewDelta),
    ("testShrinkTriggersFullRescanWithStableIds", grok.testShrinkTriggersFullRescanWithStableIds),
    ("testEventIdFallbackToSessionAndOffset", grok.testEventIdFallbackToSessionAndOffset),
    ("testTimestampSecondsMillisFallbackAndSkip", grok.testTimestampSecondsMillisFallbackAndSkip),
    ("testPrivacySentinelNeverLeaks", grok.testPrivacySentinelNeverLeaks),
    ("testAvailabilityFollowsRootExistence", grok.testAvailabilityFollowsRootExistence),
    ("testModelFallbackToSignalsThenNil", grok.testModelFallbackToSignalsThenNil),
    ("testGrokEnabledInDefaultSettings", grok.testGrokEnabledInDefaultSettings),
    ("testGeneratedPricesNeverAutoPriceGrok", grok.testGeneratedPricesNeverAutoPriceGrok),
    ("testCuratedEntryDeliberatelyPricesGrok", grok.testCuratedEntryDeliberatelyPricesGrok),
    ("testBillingTierParsedFromLogTail", grok.testBillingTierParsedFromLogTail),
    ("testBillingTailSplitAcrossFilesKeepsIndependentFirstFileRules", grok.testBillingTailSplitAcrossFilesKeepsIndependentFirstFileRules),
    ("testWeeklyCreditsPercentFromLogTail", grok.testWeeklyCreditsPercentFromLogTail),
    ("testWeeklyCreditsPercentDropsWhenLatestBillingLineLacksIt", grok.testWeeklyCreditsPercentDropsWhenLatestBillingLineLacksIt),
    ("testPlanOnlyReadingEmittedThroughRefresh", grok.testPlanOnlyReadingEmittedThroughRefresh),
    ("testWeeklyReadingEmittedThroughRefresh", grok.testWeeklyReadingEmittedThroughRefresh),
])

let grokMeterAge = GrokMeterAgeTests()
runSuite("GrokMeterAgeTests", [
    ("testA1ReleaseIdentityKeepsDisplayVersion", grokMeterAge.testA1ReleaseIdentityKeepsDisplayVersion),
    ("testA2SourceIdentityUsesMtimeAndFallbacks", grokMeterAge.testA2SourceIdentityUsesMtimeAndFallbacks),
    ("testB1AdapterUsesNewestWeeklySourceTime", grokMeterAge.testB1AdapterUsesNewestWeeklySourceTime),
    ("testB2EngineDisplaysGrokSourceAge", grokMeterAge.testB2EngineDisplaysGrokSourceAge),
    ("testB9StoredWeeklyNeverShownAfterItsReset", grokMeterAge.testB9StoredWeeklyNeverShownAfterItsReset),
    ("testB3GrokDecreaseNeedsTwoNewerRefreshTimes", grokMeterAge.testB3GrokDecreaseNeedsTwoNewerRefreshTimes),
    ("testA5GrokWindowStaleAndAsOfLabel", grokMeterAge.testA5GrokWindowStaleAndAsOfLabel),
    ("testA6OfficialQuotaCarriesFetchedAt", grokMeterAge.testA6OfficialQuotaCarriesFetchedAt),
    ("testA7EmptyLogHasNoWeeklyReading", grokMeterAge.testA7EmptyLogHasNoWeeklyReading),
    ("testB7NewerLineMovesSourceForward", grokMeterAge.testB7NewerLineMovesSourceForward),
    ("testB8NonStringTimestampKeepsBillingData", grokMeterAge.testB8NonStringTimestampKeepsBillingData),
    ("testB4OlderReplayIsFullyInert", grokMeterAge.testB4OlderReplayIsFullyInert),
    ("testB6MissingSourceFallsBackToObservedTime", grokMeterAge.testB6MissingSourceFallsBackToObservedTime),
    ("testA9TimestampParserAcceptsFractionFreeOffsetsAndRejectsGarbage", grokMeterAge.testA9TimestampParserAcceptsFractionFreeOffsetsAndRejectsGarbage),
    ("testA10DateZeroFallsBackWithoutSuffixAndSymlinkReadUsesTarget", grokMeterAge.testA10DateZeroFallsBackWithoutSuffixAndSymlinkReadUsesTarget),
])

let cursorIde = CursorIdeAdapterTests()
runSuite("CursorIdeAdapterTests", [
    ("testParsesPerRequestTokensModelAndProject", cursorIde.testParsesPerRequestTokensModelAndProject),
    ("testSmallerLaterRequestStillCounts", cursorIde.testSmallerLaterRequestStillCounts),
    ("testCacheReadAboveInputClampsUncachedInputToZero", cursorIde.testCacheReadAboveInputClampsUncachedInputToZero),
    ("testRealMoltenRoundsSumPerRequest", cursorIde.testRealMoltenRoundsSumPerRequest),
    ("testMoltenLinesAppendedBetweenRefreshesAreCounted", cursorIde.testMoltenLinesAppendedBetweenRefreshesAreCounted),
    ("testMoltenEventIdsStayUniqueAfterDaemonLogTruncation", cursorIde.testMoltenEventIdsStayUniqueAfterDaemonLogTruncation),
    ("testMoltenReplacedLogLargerThanOldOffsetIsReadFromStart", cursorIde.testMoltenReplacedLogLargerThanOldOffsetIsReadFromStart),
    ("testMoltenSameSizeReplacementIsRead", cursorIde.testMoltenSameSizeReplacementIsRead),
    ("testMoltenUpgradedMarkLearnsInodeWithoutNewLines", cursorIde.testMoltenUpgradedMarkLearnsInodeWithoutNewLines),
    ("testDaemonMarkIsDroppedOnlyWhenBothInodesDifferKnown", cursorIde.testDaemonMarkIsDroppedOnlyWhenBothInodesDifferKnown),
    ("testMoltenUnreadableTokenLinesCountAsParseErrors", cursorIde.testMoltenUnreadableTokenLinesCountAsParseErrors),
    ("testMoltenBraceInsideQuotedValueDoesNotEndMeta", cursorIde.testMoltenBraceInsideQuotedValueDoesNotEndMeta),
    ("testStructuredIdsDoNotDependOnScanState", cursorIde.testStructuredIdsDoNotDependOnScanState),
    ("testAgentHostMetaIgnoresKeysInsideQuotedValues", cursorIde.testAgentHostMetaIgnoresKeysInsideQuotedValues),
    ("testOverflowingTokenCountSaturates", cursorIde.testOverflowingTokenCountSaturates),
    ("testDaemonInodeIsKeptWhenCurrentIsUnavailable", cursorIde.testDaemonInodeIsKeptWhenCurrentIsUnavailable),
    ("testIncrementalEmitsOnlyNewLines", cursorIde.testIncrementalEmitsOnlyNewLines),
    ("testAvailabilityFollowsRootExistence", cursorIde.testAvailabilityFollowsRootExistence),
    ("testIdenticalRequestsFromBothSourcesAreBothCounted", cursorIde.testIdenticalRequestsFromBothSourcesAreBothCounted),
    ("testRefreshDropsLegacyCrossSourceStateKey", cursorIde.testRefreshDropsLegacyCrossSourceStateKey),
    ("testWatchFilesIncludesDaemonPathBeforeFileExists", cursorIde.testWatchFilesIncludesDaemonPathBeforeFileExists),
    ("testWatchFilesIncludesMoltenDaemonLog", cursorIde.testWatchFilesIncludesMoltenDaemonLog),
    ("testMoltenAgentHostPathIsBuiltinForDisclosure", cursorIde.testMoltenAgentHostPathIsBuiltinForDisclosure),
    ("testParsesMoltenAgentHostDaemonLog", cursorIde.testParsesMoltenAgentHostDaemonLog),
    ("testAgentHostMetaParserHandlesQuotedModel", cursorIde.testAgentHostMetaParserHandlesQuotedModel),
    ("testCursorEnabledInDefaultSettings", cursorIde.testCursorEnabledInDefaultSettings),
])

let antigravityDisplay = AntigravityQuotaDisplayTests()
runSuite("AntigravityQuotaDisplayTests", [
    ("testExpandLimitStatesIntoTwoBuckets", antigravityDisplay.testExpandLimitStatesIntoTwoBuckets),
    ("testOrderedGroupsPutsGeminiBeforeClaudeAndStillShowsLegacyArgon", antigravityDisplay.testOrderedGroupsPutsGeminiBeforeClaudeAndStillShowsLegacyArgon),
    ("testAntigravityMenuSegmentsGroupBuckets", antigravityDisplay.testAntigravityMenuSegmentsGroupBuckets),
])

let cursorQuota = CursorQuotaTests()
runSuite("CursorQuotaTests", [
    ("testParseCurrentPeriodUsageJSON", cursorQuota.testParseCurrentPeriodUsageJSON),
    ("testExpandLimitStatesSplitsCursorIde", cursorQuota.testExpandLimitStatesSplitsCursorIde),
    ("testHTTP401MapsToKeyRejected", cursorQuota.testHTTP401MapsToKeyRejected),
    ("testPartitionAndMenuSegmentsGroupCursorMeters", cursorQuota.testPartitionAndMenuSegmentsGroupCursorMeters),
])

let cursorStateAuth = CursorStateAuthTests()
runSuite("CursorStateAuthTests", [
    ("testLoadAccessTokenFromItemTable", cursorStateAuth.testLoadAccessTokenFromItemTable),
    ("testMissingKeyReturnsNil", cursorStateAuth.testMissingKeyReturnsNil),
    ("testEncryptedAtRestTokenIsRejected", cursorStateAuth.testEncryptedAtRestTokenIsRejected),
])

let cursorBearerFile = CursorBearerFileTests()
runSuite("CursorBearerFileTests", [
    ("testReadsBearerFile", cursorBearerFile.testReadsBearerFile),
    ("testRejectsSealedCiphertextInFile", cursorBearerFile.testRejectsSealedCiphertextInFile),
])

let antigravityQuota = AntigravityQuotaFetcherTests()
runSuite("AntigravityQuotaFetcherTests", [
    ("testParseUsageJSONAndGeminiRateLimit", antigravityQuota.testParseUsageJSONAndGeminiRateLimit),
])

let agy = AgyAdapterTests()
runSuite("AgyAdapterTests", [
    ("testParsesTokensModelAndProject", agy.testParsesTokensModelAndProject),
    ("testSkipsZeroTokenLines", agy.testSkipsZeroTokenLines),
    ("testIncrementalEmitsOnlyNewLines", agy.testIncrementalEmitsOnlyNewLines),
    ("testPrivacySentinelNeverLeaks", agy.testPrivacySentinelNeverLeaks),
    ("testAvailabilityFollowsRootExistence", agy.testAvailabilityFollowsRootExistence),
    ("testOfficialQuotaFetchOptIn", agy.testOfficialQuotaFetchOptIn),
    ("testListsTranscriptsUnderHiddenSystemGenerated", agy.testListsTranscriptsUnderHiddenSystemGenerated),
    ("testCacheReadTokensUseDeltasNotCumulativeSum", agy.testCacheReadTokensUseDeltasNotCumulativeSum),
    ("testIgnoresChunkTranscripts", agy.testIgnoresChunkTranscripts),
])

let agyStale = AntigravityStaleQuotaTests()
runSuite("AntigravityStaleQuotaTests", [
    ("testPersistedSnapshotHiddenWhenOfficialFetchDisabled", agyStale.testPersistedSnapshotHiddenWhenOfficialFetchDisabled),
    ("testPersistedSnapshotShownWhenOfficialFetchEnabled", agyStale.testPersistedSnapshotShownWhenOfficialFetchEnabled),
    ("testSetAntigravityOfficialQuotaEnabledTogglesSnapshotVisibility", agyStale.testSetAntigravityOfficialQuotaEnabledTogglesSnapshotVisibility),
    ("testFreshSnapshotIsLiveWithoutAgeLabel", agyStale.testFreshSnapshotIsLiveWithoutAgeLabel),
    ("testSnapshotAtThresholdIsNotYetStale", agyStale.testSnapshotAtThresholdIsNotYetStale),
    ("testOldSnapshotMarkedStaleAndLabelled", agyStale.testOldSnapshotMarkedStaleAndLabelled),
    ("testWindowsPastResetDropTheirOldValue", agyStale.testWindowsPastResetDropTheirOldValue),
    ("testFiveHourWithoutResetExpiresAfterItsWindow", agyStale.testFiveHourWithoutResetExpiresAfterItsWindow),
    ("testDashboardBucketSummaryDropsExpiredValue", agyStale.testDashboardBucketSummaryDropsExpiredValue),
])

let agyThrottle = AntigravityQuotaThrottleTests()
runSuite("AntigravityQuotaThrottleTests", [
    ("testFirstRefreshFetchesSnapshotAndReading", agyThrottle.testFirstRefreshFetchesSnapshotAndReading),
    ("testSecondRefreshAt299SecondsSkipsAndReturnsNoObservation", agyThrottle.testSecondRefreshAt299SecondsSkipsAndReturnsNoObservation),
    ("testRefreshAtExactly300SecondsFetches", agyThrottle.testRefreshAtExactly300SecondsFetches),
    ("testNilFetchStillConsumesSlotUntil300Seconds", agyThrottle.testNilFetchStillConsumesSlotUntil300Seconds),
    ("testClockMovingBackwardsFetches", agyThrottle.testClockMovingBackwardsFetches),
    ("testDisabledAdapterNeverFetchesAcrossTimes", agyThrottle.testDisabledAdapterNeverFetchesAcrossTimes),
    ("testStructCopySharesThrottle", agyThrottle.testStructCopySharesThrottle),
    ("testNewAdapterFetchesImmediately", agyThrottle.testNewAdapterFetchesImmediately),
    ("testConcurrentRefreshesClaimOnlyOneSlot", agyThrottle.testConcurrentRefreshesClaimOnlyOneSlot),
    ("testThrottleNormalizesNaNAndNegativeIntervals", agyThrottle.testThrottleNormalizesNaNAndNegativeIntervals),
    ("testTranscriptEventsRemainOnThrottledRefresh", agyThrottle.testTranscriptEventsRemainOnThrottledRefresh),
    ("testCoordinatorPreservesDashboardQuotaAcrossThrottledRefreshes", agyThrottle.testCoordinatorPreservesDashboardQuotaAcrossThrottledRefreshes),
])

let ledger = LedgerTests()
runSuite("LedgerTests", [
    ("testDedupeAndPersistence", ledger.testDedupeAndPersistence),
    ("testLegacyAgyProviderIdCanonicalizesOnLoad", ledger.testLegacyAgyProviderIdCanonicalizesOnLoad),
    ("testQueries", ledger.testQueries),
    ("testForEachParityAndHalfOpenInterval", ledger.testForEachParityAndHalfOpenInterval),
    ("testForEachEventReentrantMutationIsSafe", ledger.testForEachEventReentrantMutationIsSafe),
    ("testRevisionAdvancesOnCommitsOnly", ledger.testRevisionAdvancesOnCommitsOnly),
])

let trustMachine = TrustHealthMachineTests()
runSuite("TrustHealthMachineTests", [
    ("testEveryStateEntryAndExit", trustMachine.testEveryStateEntryAndExit),
    ("testSchemaKillEscalationPathsAndAbsorbing", trustMachine.testSchemaKillEscalationPathsAndAbsorbing),
    ("testReactivateSemantics", trustMachine.testReactivateSemantics),
    ("testStaleOverlayAndRecoveryMapping", trustMachine.testStaleOverlayAndRecoveryMapping),
])

let trustFreshness = TrustFreshnessTests()
runSuite("TrustFreshnessTests", [
    ("testNilObservationNeverStale", trustFreshness.testNilObservationNeverStale),
    ("testHysteresisBands", trustFreshness.testHysteresisBands),
    ("testNegativeAgeIsClockChangedNotStale", trustFreshness.testNegativeAgeIsClockChangedNotStale),
])

let trustOrdering = TrustOrderingTests()
runSuite("TrustOrderingTests", [
    ("testSameOrderedSequenceIsDeterministic", trustOrdering.testSameOrderedSequenceIsDeterministic),
    ("testCrossSourcePermutationsSafetyInvariant", trustOrdering.testCrossSourcePermutationsSafetyInvariant),
    ("testStabilizationConvergence", trustOrdering.testStabilizationConvergence),
])

let trustWiring = TrustWiringTests()
runSuite("TrustWiringTests", [
    ("testActiveOkAfterSuccessfulRefresh", trustWiring.testActiveOkAfterSuccessfulRefresh),
    ("testDisabledBeatsEverything", trustWiring.testDisabledBeatsEverything),
    ("testFailedRefreshIsTransientErrorNotStaleNotGeneric", trustWiring.testFailedRefreshIsTransientErrorNotStaleNotGeneric),
    ("testStaleWhenObservationWindowExceededAndParseWarnings", trustWiring.testStaleWhenObservationWindowExceededAndParseWarnings),
])

let grokQuota = GrokQuotaTests()
runSuite("GrokQuotaTests", [
    ("testCreditUsagePercentParsesAsWeeklyQuota", grokQuota.testCreditUsagePercentParsesAsWeeklyQuota),
    ("testEnvelopeClassification", grokQuota.testEnvelopeClassification),
    ("testHTTPStatusAndOversizedMapping", grokQuota.testHTTPStatusAndOversizedMapping),
    ("testObservationEventMappingAndMachineIntegration", grokQuota.testObservationEventMappingAndMachineIntegration),
    ("testRequestShapeAndRedirectRefusal", grokQuota.testRequestShapeAndRedirectRefusal),
    ("testKeyParserNestedRealSchemaAndNarrow", grokQuota.testKeyParserNestedRealSchemaAndNarrow),
    ("testKeyParserNarrowIgnoresAdversarialSiblingTypes", grokQuota.testKeyParserNarrowIgnoresAdversarialSiblingTypes),
    ("testKeyParserMultiAccountDeterministicSelection", grokQuota.testKeyParserMultiAccountDeterministicSelection),
    ("testKeyParserFormatUnrecognizedVsRetryable", grokQuota.testKeyParserFormatUnrecognizedVsRetryable),
    ("testKeyParserOneBadEntryDoesNotKillValidSibling", grokQuota.testKeyParserOneBadEntryDoesNotKillValidSibling),
    ("testIssuerExactHostNotSubstring", grokQuota.testIssuerExactHostNotSubstring),
    ("testExpiresAtFractionalSecondsUsedInSelection", grokQuota.testExpiresAtFractionalSecondsUsedInSelection),
    ("testPolicyZeroEgressWhenDisabledAndFull401Cycle", grokQuota.testPolicyZeroEgressWhenDisabledAndFull401Cycle),
    ("testCredentialChangeGate", grokQuota.testCredentialChangeGate),
    ("testGrokChromeWeeklyOnly", grokQuota.testGrokChromeWeeklyOnly),
])

let percentShares = PercentSharesTests()
runSuite("PercentSharesTests", [
    ("testSharesSumToExactly100", percentShares.testSharesSumToExactly100),
    ("testSharesExtremeScaledAndRowQuota", percentShares.testSharesExtremeScaledAndRowQuota),
    ("testReportProjectShareColumnUsesGroupQuota", percentShares.testReportProjectShareColumnUsesGroupQuota),
])

let aggCache = AggregationCacheTests()
runSuite("AggregationCacheTests", [
    ("testProjectPageCacheHitAndInvalidation", aggCache.testProjectPageCacheHitAndInvalidation),
    ("testProjectPageRevisionAdvancesOnPayloadChangeSameShape", aggCache.testProjectPageRevisionAdvancesOnPayloadChangeSameShape),
    ("testTrendsInvalidatesOnNewEvents", aggCache.testTrendsInvalidatesOnNewEvents),
    ("testTrendsSeesFutureTimestampedEventAsNowAdvances", aggCache.testTrendsSeesFutureTimestampedEventAsNowAdvances),
    ("testTrendsCacheMissesWhenRetentionCutoffPassesOldestEvent", aggCache.testTrendsCacheMissesWhenRetentionCutoffPassesOldestEvent),
    ("testTrendsCachePreservedWhileBothCutoffsPrecedeOldestEvent", aggCache.testTrendsCachePreservedWhileBothCutoffsPrecedeOldestEvent),
    ("testTrendsCacheEqualityBoundaryAtCutoff", aggCache.testTrendsCacheEqualityBoundaryAtCutoff),
    ("testTrendsCacheInvalidatesWhenRetentionSettingGrows", aggCache.testTrendsCacheInvalidatesWhenRetentionSettingGrows),
])

let limits = LimitEngineTests()
runSuite("LimitEngineTests", [
    ("testMonotonicGuardWithinWindow", limits.testMonotonicGuardWithinWindow),
    ("testUsedPercentCappedAtHundred", limits.testUsedPercentCappedAtHundred),
    ("testSameWindowZeroWindowMinutesDoesNotClobberStoredLength", limits.testSameWindowZeroWindowMinutesDoesNotClobberStoredLength),
    ("testExpiredWindowRolloverAdoptsFirstReading", limits.testExpiredWindowRolloverAdoptsFirstReading),
    ("testLiveWindowTakeoverNeedsSecondReading", limits.testLiveWindowTakeoverNeedsSecondReading),
    ("testBackendFlapSingleReadingCannotPoisonWindow", limits.testBackendFlapSingleReadingCannotPoisonWindow),
    ("testPendingConfirmationSurvivesEngineReload", limits.testPendingConfirmationSurvivesEngineReload),
    ("testDuplicateReplayCannotConfirmPending", limits.testDuplicateReplayCannotConfirmPending),
    ("testOldObservationsAreFullyInert", limits.testOldObservationsAreFullyInert),
    ("testStaleCandidateWindowRejected", limits.testStaleCandidateWindowRejected),
    ("testSweepThenAdoptEmitsSingleReset", limits.testSweepThenAdoptEmitsSingleReset),
    ("testOldSameWindowReplayKeepsPendingAlive", limits.testOldSameWindowReplayKeepsPendingAlive),
    ("testEarlierResetWindowRecoversFlapCapturedSlot", limits.testEarlierResetWindowRecoversFlapCapturedSlot),
    ("testPendingKeepsMonotonicMaxWithinCandidateWindow", limits.testPendingKeepsMonotonicMaxWithinCandidateWindow),
    ("testOutOfOrderIncumbentReadingKeepsNewerPending", limits.testOutOfOrderIncumbentReadingKeepsNewerPending),
    ("testNilResetIncumbentAdoptsResetBearingReadingImmediately", limits.testNilResetIncumbentAdoptsResetBearingReadingImmediately),
    ("testFreshIncumbentReadingCancelsPending", limits.testFreshIncumbentReadingCancelsPending),
    ("testThirdWindowCandidateReplacesPending", limits.testThirdWindowCandidateReplacesPending),
    ("testNilResetRolloverAcceptsLowerAndEmitsReset", limits.testNilResetRolloverAcceptsLowerAndEmitsReset),
    ("testHistoryDedupPreservesSlopeAcrossEqualRefreshes", limits.testHistoryDedupPreservesSlopeAcrossEqualRefreshes),
    ("testThresholdCrossingsAndExhausted", limits.testThresholdCrossingsAndExhausted),
    ("testExpiredWindowShowsRecoveredAndSweepEmitsReset", limits.testExpiredWindowShowsRecoveredAndSweepEmitsReset),
    ("testClaudeOfficialReadingsAreShown", limits.testClaudeOfficialReadingsAreShown),
    ("testClaudeStaleReadingsBecomeUnknownUntilFreshReading", limits.testClaudeStaleReadingsBecomeUnknownUntilFreshReading),
    ("testClaudeExpiredFiveHourIsUnknownRightAfterReset", limits.testClaudeExpiredFiveHourIsUnknownRightAfterReset),
    ("testClaudeFiveHourIsUnknownEvenWhenWeeklyReadingIsStillFutureDated", limits.testClaudeFiveHourIsUnknownEvenWhenWeeklyReadingIsStillFutureDated),
    ("testClaudeExpiredFiveHourIsUnknownWhenLedgerShowsPostResetActivity", limits.testClaudeExpiredFiveHourIsUnknownWhenLedgerShowsPostResetActivity),
    ("testClaudeExpiredFiveHourDoesNotHoldRecoveredZeroAtResetBoundary", limits.testClaudeExpiredFiveHourDoesNotHoldRecoveredZeroAtResetBoundary),
    ("testClaudeWithoutReadingsIsUnknownNotGuessed", limits.testClaudeWithoutReadingsIsUnknownNotGuessed),
    ("testClaudeExpiredFiveHourWithLiveWeekly", limits.testClaudeExpiredFiveHourWithLiveWeekly),
    ("testClaudeReadingAtWarnThresholdWarns", limits.testClaudeReadingAtWarnThresholdWarns),
    ("testSweepDoesNotCelebrateStaleExpiry", limits.testSweepDoesNotCelebrateStaleExpiry),
    ("testSweepStillCelebratesFreshExpiry", limits.testSweepStillCelebratesFreshExpiry),
    ("testFoldRolloverProcessedLateAdoptsSilently", limits.testFoldRolloverProcessedLateAdoptsSilently),
    // 同窗官方下修(二筆確認;DATA_SOURCES policy 通道 (c))
    ("testSameWindowSingleLowerReadingStaysPinned", limits.testSameWindowSingleLowerReadingStaysPinned),
    ("testSameWindowDecreaseAdoptsAfterTwoNewerReadings", limits.testSameWindowDecreaseAdoptsAfterTwoNewerReadings),
    ("testSameWindowDecreaseReplayCannotSelfConfirm", limits.testSameWindowDecreaseReplayCannotSelfConfirm),
    ("testSameWindowDecreaseSecondReadingSlightlyHigherStillConfirms", limits.testSameWindowDecreaseSecondReadingSlightlyHigherStillConfirms),
    ("testRisingReadingClearsPendingDecrease", limits.testRisingReadingClearsPendingDecrease),
    ("testDecreaseEpsilonBoundary", limits.testDecreaseEpsilonBoundary),
    ("testPendingDecreaseSurvivesEngineReload", limits.testPendingDecreaseSurvivesEngineReload),
    ("testCorrectedSurfacesOnly24Hours", limits.testCorrectedSurfacesOnly24Hours),
    ("testPrimaryOnlyReadingsDoNotDisturbStaleWeekly", limits.testPrimaryOnlyReadingsDoNotDisturbStaleWeekly),
    ("testOutOfOrderHighReadingKeepsPendingDecrease", limits.testOutOfOrderHighReadingKeepsPendingDecrease),
    ("testPlanOnlyReadingSetsPlanTypeWithoutWindows", limits.testPlanOnlyReadingSetsPlanTypeWithoutWindows),
    ("testCodexWeeklyOnlySnapshotTombstonesFiveHour", limits.testCodexWeeklyOnlySnapshotTombstonesFiveHour),
    ("testOfficialWindowStatusExposureMatchesArbitration", limits.testOfficialWindowStatusExposureMatchesArbitration),
])

let pricing = PricingTests()
runSuite("PricingTests", [
    ("testMatchingAndCost", pricing.testMatchingAndCost),
    ("testUnknownModelIsNotSilentlyPriced", pricing.testUnknownModelIsNotSilentlyPriced),
    ("testUserOverrideBeatsBuiltin", pricing.testUserOverrideBeatsBuiltin),
    ("testBundledPriceListCoversCurrentModels", pricing.testBundledPriceListCoversCurrentModels),
    ("testFastModeSpeedPricing", pricing.testFastModeSpeedPricing),
    ("testPriceIndexSemantics", pricing.testPriceIndexSemantics),
    ("testPriceKeyCollisionAndExactVsWildcardOverrideParity", pricing.testPriceKeyCollisionAndExactVsWildcardOverrideParity),
])

let canonicalVersion = CanonicalVersionTests()
runSuite("CanonicalVersionTests", [
    ("testFixtureLoadsFrozenVectorCounts", canonicalVersion.testFixtureLoadsFrozenVectorCounts),
    ("testAcceptVectorsResolveToExpectedFields", canonicalVersion.testAcceptVectorsResolveToExpectedFields),
    ("testRejectVectorsAreRefused", canonicalVersion.testRejectVectorsAreRefused),
    ("testOrderVectorsAreSemantic", canonicalVersion.testOrderVectorsAreSemantic),
    ("testBashScriptAgreesWithSwiftOnEveryVector", canonicalVersion.testBashScriptAgreesWithSwiftOnEveryVector),
    ("testAssetNameTagAndCaskURLAgreeMechanically", canonicalVersion.testAssetNameTagAndCaskURLAgreeMechanically),
])

let appVersionInfo = AppVersionInfoTests()
runSuite("AppVersionInfoTests", [
    ("testReleaseBuildWithCanonicalTagHasFullIdentity", appVersionInfo.testReleaseBuildWithCanonicalTagHasFullIdentity),
    ("testReleaseBuildWithMissingTagFailsClosed", appVersionInfo.testReleaseBuildWithMissingTagFailsClosed),
    ("testReleaseBuildWithMalformedOrLegacyTagFailsClosed", appVersionInfo.testReleaseBuildWithMalformedOrLegacyTagFailsClosed),
    ("testReleaseTagWhoseCoreDisagreesWithShortVersionFailsClosed", appVersionInfo.testReleaseTagWhoseCoreDisagreesWithShortVersionFailsClosed),
    ("testSourceAndDevBuildsNeverCarryAReleaseIdentity", appVersionInfo.testSourceAndDevBuildsNeverCarryAReleaseIdentity),
    ("testUnknownOrMissingBuildChannelHasNoReleaseIdentity", appVersionInfo.testUnknownOrMissingBuildChannelHasNoReleaseIdentity),
    ("testDisplayVersionRejectsNonCanonicalShortVersion", appVersionInfo.testDisplayVersionRejectsNonCanonicalShortVersion),
    ("testDisplayVersionDiffersAcrossPrereleaseIterations", appVersionInfo.testDisplayVersionDiffersAcrossPrereleaseIterations),
])

let versionWiring = VersionIdentityWiringGuardTests()
runSuite("VersionIdentityWiringGuardTests", [
    ("testAppAndCLIReadVersionOnlyThroughAppVersionInfo", versionWiring.testAppAndCLIReadVersionOnlyThroughAppVersionInfo),
    ("testGrokKillMarkerUsesDisplayVersion", versionWiring.testGrokKillMarkerUsesDisplayVersion),
    ("testUpdateCheckerUsesCanonicalIdentityAndBoundedPagination", versionWiring.testUpdateCheckerUsesCanonicalIdentityAndBoundedPagination),
])

let updateModel = UpdateModelTests()
runSuite("UpdateModelTests", [
    ("testUpdateOfferedAlongTheChannelLadder", updateModel.testUpdateOfferedAlongTheChannelLadder),
    ("testChannelFloorAppliesAcrossCoreVersions", updateModel.testChannelFloorAppliesAcrossCoreVersions),
    ("testMalformedCanonicalTagsAreIgnored", updateModel.testMalformedCanonicalTagsAreIgnored),
    ("testLegacyAlphaTagsNeverEnterCanonicalOrdering", updateModel.testLegacyAlphaTagsNeverEnterCanonicalOrdering),
    ("testPrereleaseFlagMustAgreeWithTagChannel", updateModel.testPrereleaseFlagMustAgreeWithTagChannel),
    ("testIterationOrderingIsNumericNotLexical", updateModel.testIterationOrderingIsNumericNotLexical),
    ("testDraftsAreIgnored", updateModel.testDraftsAreIgnored),
    ("testCanonicalSkipSuppressesThatVersionAndOlder", updateModel.testCanonicalSkipSuppressesThatVersionAndOlder),
    ("testLegacySkippedTagDoesNotSuppressCanonicalUpdates", updateModel.testLegacySkippedTagDoesNotSuppressCanonicalUpdates),
    ("testHighestApplicableWins", updateModel.testHighestApplicableWins),
    ("testEqualOrOlderIsNotAnUpdate", updateModel.testEqualOrOlderIsNotAnUpdate),
    ("testReleasesPageURLRequestsHundredPerPageOnFixedEndpoint", updateModel.testReleasesPageURLRequestsHundredPerPageOnFixedEndpoint),
    ("testStableFoundBehindManyNewerPrereleasesAcrossPages", updateModel.testStableFoundBehindManyNewerPrereleasesAcrossPages),
    ("testSelectionIgnoresApiResponseOrder", updateModel.testSelectionIgnoresApiResponseOrder),
    ("testPaginationTerminatesAtTheSafetyCap", updateModel.testPaginationTerminatesAtTheSafetyCap),
    ("testCapReachedWithANextPageMakesNoDecision", updateModel.testCapReachedWithANextPageMakesNoDecision),
    ("testMalformedAndLegacyPagesCannotChangeSelection", updateModel.testMalformedAndLegacyPagesCannotChangeSelection),
    ("testPaginationStopsOnlyWithoutANextPageOrAtTheCap", updateModel.testPaginationStopsOnlyWithoutANextPageOrAtTheCap),
    ("testAFailedPageFailsTheWholeCheck", updateModel.testAFailedPageFailsTheWholeCheck),
    ("testLinkHeaderNextDetection", updateModel.testLinkHeaderNextDetection),
])

let report = ReportTests()
runSuite("ReportTests", [
    ("testReportSectionsAndRedaction", report.testReportSectionsAndRedaction),
])

let fmtUSDTests = FmtUSDTests()
runSuite("FmtUSDTests", [
    ("testThousandsSeparatorAndDecimals", fmtUSDTests.testThousandsSeparatorAndDecimals),
    ("testFmtTokensUnifiedDialect", fmtUSDTests.testFmtTokensUnifiedDialect),
])

let localTime = LocalTimeTests()
runSuite("LocalTimeTests", [
    ("testFormatsWithUTCOffset", localTime.testFormatsWithUTCOffset),
])

let integration = CoordinatorIntegrationTests()
runSuite("CoordinatorIntegrationTests", [
    ("testEndToEndRefreshAndExport", integration.testEndToEndRefreshAndExport),
    ("testRefreshPreservesUnavailableProviderHistory", integration.testRefreshPreservesUnavailableProviderHistory),
    ("testWatchPlanWatchesExistingDirsAndStatuslineTriggers", integration.testWatchPlanWatchesExistingDirsAndStatuslineTriggers),
])

let fileLock = FileLockTests()
runSuite("FileLockTests", [
    ("testExclusiveAcquireAndRelease", fileLock.testExclusiveAcquireAndRelease),
])

let crossProcess = LedgerCrossProcessTests()
runSuite("LedgerCrossProcessTests", [
    ("testTwoProcessesSeeEachOtherAndDedupe", crossProcess.testTwoProcessesSeeEachOtherAndDedupe),
    ("testAppendAfterPartialFinalLinePreservesNewEventOnReload",
     crossProcess.testAppendAfterPartialFinalLinePreservesNewEventOnReload),
])

let sharedSettings = SharedSettingsTests()
runSuite("SharedSettingsTests", [
    ("testCLIReadsGUISettingsFile", sharedSettings.testCLIReadsGUISettingsFile),
    ("testSettingsWithRemovedBudgetKeysStillLoad", sharedSettings.testSettingsWithRemovedBudgetKeysStillLoad),
])

let displaySettingLimits = DisplaySettingLimitsTests()
runSuite("DisplaySettingLimitsTests", [
    ("testExtremeRefreshIntervalsAreClampedToTheSlider", displaySettingLimits.testExtremeRefreshIntervalsAreClampedToTheSlider),
    ("testTheAppReadsTheRefreshIntervalOnlyThroughTheLimit", displaySettingLimits.testTheAppReadsTheRefreshIntervalOnlyThroughTheLimit),
])

let compactionLock = CompactionLockTests()
runSuite("CompactionLockTests", [
    ("testInitIsReadOnlyAndCompactionRunsUnderRefresh", compactionLock.testInitIsReadOnlyAndCompactionRunsUnderRefresh),
])

let scanStateCache = ScanStateCacheTests()
runSuite("ScanStateCacheTests", [
    ("testIdleRefreshSkipsScanStateRewrite", scanStateCache.testIdleRefreshSkipsScanStateRewrite),
    ("testLimitsAreStoredBeforeMarks", scanStateCache.testLimitsAreStoredBeforeMarks),
    ("testFirstReadOfTheLogsRestoresLimitsQuietly", scanStateCache.testFirstReadOfTheLogsRestoresLimitsQuietly),
    ("testPagesShowUsageAndLimitsOfTheSameRefresh", scanStateCache.testPagesShowUsageAndLimitsOfTheSameRefresh),
    ("testCrossProcessScanStateChangeObservedAndPreserved",
     scanStateCache.testCrossProcessScanStateChangeObservedAndPreserved),
])

let retentionCharacterization = RetentionObservabilityCharacterizationTests()
runSuite("RetentionObservabilityCharacterizationTests", [
    ("testExpiredEventsRemainObservableUntilPhysicalCompaction",
     retentionCharacterization.testExpiredEventsRemainObservableUntilPhysicalCompaction),
])

let dashboardTodayChrome = DashboardTodayChromeTests()
runSuite("DashboardTodayChromeTests", [
    ("testFableWeekCountsOnlyClaudeCodeFableInSevenDays", dashboardTodayChrome.testFableWeekCountsOnlyClaudeCodeFableInSevenDays),
    ("testTodayTotalsUseLocalDayAtPositiveAndNegativeOffsets", dashboardTodayChrome.testTodayTotalsUseLocalDayAtPositiveAndNegativeOffsets),
    ("testTodayChromeFalseSkipsThreeLedgerWalks", dashboardTodayChrome.testTodayChromeFalseSkipsThreeLedgerWalks),
    ("testUsageJSONIdenticalWithoutTodayChrome", dashboardTodayChrome.testUsageJSONIdenticalWithoutTodayChrome),
    ("testPreservingTodayAnalyticsCarriesCharts", dashboardTodayChrome.testPreservingTodayAnalyticsCarriesCharts),
    ("testOutOfOrderAppendComesBackSorted", dashboardTodayChrome.testOutOfOrderAppendComesBackSorted),
])

let refreshLock = RefreshLockTests()
runSuite("RefreshLockTests", [
    ("testRefreshSkipsWhenLockHeldByAnotherProcess", refreshLock.testRefreshSkipsWhenLockHeldByAnotherProcess),
])

let brandTests = ProviderBrandTests()
runSuite("ProviderBrandTests", [
    ("testTodayActivityPercentShowsWhenNoQuotaWindows", brandTests.testTodayActivityPercentShowsWhenNoQuotaWindows),
    ("testBadgesAlphabeticalOmitMissingAndSeverity", brandTests.testBadgesAlphabeticalOmitMissingAndSeverity),
    ("testNoReadingAndNoActivityGetsNoBadge", brandTests.testNoReadingAndNoActivityGetsNoBadge),
    ("testCompactShowsProviderWhenOnlyWeeklyWarns", brandTests.testCompactShowsProviderWhenOnlyWeeklyWarns),
    ("testFiveHourMissingWithWeeklyPresentShowsDash", brandTests.testFiveHourMissingWithWeeklyPresentShowsDash),
    ("testSeverityThresholdsAndCompactFilter", brandTests.testSeverityThresholdsAndCompactFilter),
    ("testAccessibilitySummaryUsesFullNames", brandTests.testAccessibilitySummaryUsesFullNames),
    ("testGrokWeeklyOnlyBadgeDropsFiveHourSlot", brandTests.testGrokWeeklyOnlyBadgeDropsFiveHourSlot),
    ("testIdentityDotsAreStableAndDistinct", brandTests.testIdentityDotsAreStableAndDistinct),
])

let hourly = HourlyBreakdownTests()
runSuite("HourlyBreakdownTests", [
    ("testBucketsCarryBreakdownAndTopProject", hourly.testBucketsCarryBreakdownAndTopProject),
])

let resetLabel = ResetLabelTests()
runSuite("ResetLabelTests", [
    ("testCountdownForms", resetLabel.testCountdownForms),
    ("testAccessibilityFullSentence", resetLabel.testAccessibilityFullSentence),
    ("testDayLabelWeeklyMonthly", resetLabel.testDayLabelWeeklyMonthly),
    ("testElapsedFractionProRata", resetLabel.testElapsedFractionProRata),
])

let privRedaction = PrivacyRedactionTests()
runSuite("PrivacyRedactionTests", [
    ("testDisplayProjectNameNormal", privRedaction.testDisplayProjectNameNormal),
    ("testDisplayProjectNamePathLikeNameBasenamed", privRedaction.testDisplayProjectNamePathLikeNameBasenamed),
    ("testDisplayProjectNameNilNameFallsToBasename", privRedaction.testDisplayProjectNameNilNameFallsToBasename),
    ("testDisplayProjectNameEmpty", privRedaction.testDisplayProjectNameEmpty),
    ("testDisplayProjectNameWindowsAndUNCBasenamed", privRedaction.testDisplayProjectNameWindowsAndUNCBasenamed),
    ("testSafeDataQualitySlashFreeSecretsDropped", privRedaction.testSafeDataQualitySlashFreeSecretsDropped),
    ("testSafeDataQualityKnownTemplateKept", privRedaction.testSafeDataQualityKnownTemplateKept),
    ("testSafeDataQualityUnparsableInjectedTailDropped", privRedaction.testSafeDataQualityUnparsableInjectedTailDropped),
    ("testSafeDataQualityDropsRawErrorAndPath", privRedaction.testSafeDataQualityDropsRawErrorAndPath),
    ("testSafeDataQualityUnknownPathyStringGeneralized", privRedaction.testSafeDataQualityUnknownPathyStringGeneralized),
    ("testSafeDataQualityCorrectedDropsAbsoluteTime", privRedaction.testSafeDataQualityCorrectedDropsAbsoluteTime),
    ("testSafeDataQualityPercentUnavailableKeptWithoutPath", privRedaction.testSafeDataQualityPercentUnavailableKeptWithoutPath),
])

let reportRedaction = ReportRedactionTests()
runSuite("ReportRedactionTests", [
    ("testReportNoFullPathWhenProjectNameNil", reportRedaction.testReportNoFullPathWhenProjectNameNil),
    ("testReportSinkDefensiveAgainstPathName", reportRedaction.testReportSinkDefensiveAgainstPathName),
    ("testReportNoRawParserError", reportRedaction.testReportNoRawParserError),
    ("testReportScrubsPathShapedModelIdAndPricingSource", reportRedaction.testReportScrubsPathShapedModelIdAndPricingSource),
    ("testRefreshErrorEmbeddingUnparsableNotMisclassified", reportRedaction.testRefreshErrorEmbeddingUnparsableNotMisclassified),
    ("testUnparsableCountIsPositional", reportRedaction.testUnparsableCountIsPositional),
    ("testDisplayModelIdAndSafeLabel", reportRedaction.testDisplayModelIdAndSafeLabel),
    ("testAbsolutePathScrubCatchesSchemeAndEmbeddedForms", reportRedaction.testAbsolutePathScrubCatchesSchemeAndEmbeddedForms),
    ("testAbsolutePathScrubTildeUserAndFileHost", reportRedaction.testAbsolutePathScrubTildeUserAndFileHost),
    ("testAbsolutePathScrubCompoundURLNotBypassed", reportRedaction.testAbsolutePathScrubCompoundURLNotBypassed),
    ("testProjectSummaryBasenamesPathAtSource", reportRedaction.testProjectSummaryBasenamesPathAtSource),
])

let menuMetrics = MenuPanelMetricsTests()
runSuite("MenuPanelMetricsTests", [
    ("testWindowColumnFitsWorstCase", menuMetrics.testWindowColumnFitsWorstCase),
    ("testPanelWidthAccommodatesColumns", menuMetrics.testPanelWidthAccommodatesColumns),
    ("testMeterResetColumnFitsEnglish", menuMetrics.testMeterResetColumnFitsEnglish),
    ("testPaceMarkerSnapsToWholePixels", menuMetrics.testPaceMarkerSnapsToWholePixels),
])

let statusRenderer = StatusRendererTests()
runSuite("StatusRendererTests", [
    ("testStatusDefaultSuppressesPathsErrorsAndControls", statusRenderer.testStatusDefaultSuppressesPathsErrorsAndControls),
    ("testStatusFullPassesRawButStripsControls", statusRenderer.testStatusFullPassesRawButStripsControls),
    ("testStatusProjectIdFallbackStripsControls", statusRenderer.testStatusProjectIdFallbackStripsControls),
    ("testStatusPlanLabelPolicy", statusRenderer.testStatusPlanLabelPolicy),
    ("testSourcesDisclosureRendering", statusRenderer.testSourcesDisclosureRendering),
    ("testRootDisclosureClassify", statusRenderer.testRootDisclosureClassify),
    ("testAdapterDisclosureCustomRoots", statusRenderer.testAdapterDisclosureCustomRoots),
    ("testFmtWindowStateVocabulary", statusRenderer.testFmtWindowStateVocabulary),
    ("testStatusSplitsLocalUsageFromReportedLimits", statusRenderer.testStatusSplitsLocalUsageFromReportedLimits),
    ("testStatusClaudeHeaderSaysAccountLevel", statusRenderer.testStatusClaudeHeaderSaysAccountLevel),
    ("testFmtWindowStaleAndCorrectedMarkers", statusRenderer.testFmtWindowStaleAndCorrectedMarkers),
    ("testStatusClaudeUnavailableFiveHourKeepsWeekly", statusRenderer.testStatusClaudeUnavailableFiveHourKeepsWeekly),
])

let codexPrivacy = CodexPrivacyTests()
runSuite("CodexPrivacyTests", [
    ("testCodexAdapterIgnoresMessageContent", codexPrivacy.testCodexAdapterIgnoresMessageContent),
    ("testCodexAdapterUsesNarrowDecoder", codexPrivacy.testCodexAdapterUsesNarrowDecoder),
    ("testCodexDecoderStrictnessAndFallbacks", codexPrivacy.testCodexDecoderStrictnessAndFallbacks),
])

let claudePrivacy = ClaudePrivacyTests()
runSuite("ClaudePrivacyTests", [
    ("testClaudeAdapterIgnoresMessageContent", claudePrivacy.testClaudeAdapterIgnoresMessageContent),
    ("testClaudeAdapterUsesNarrowDecoder", claudePrivacy.testClaudeAdapterUsesNarrowDecoder),
])

let openCode = OpenCodeAdapterTests()
runSuite("OpenCodeAdapterTests", [
    ("testHappyPathFoldsAndEmitsProviderCost", openCode.testHappyPathFoldsAndEmitsProviderCost),
    ("testIncrementalDeltaOnly", openCode.testIncrementalDeltaOnly),
    ("testRegressionThenRegrowthNeverCollides", openCode.testRegressionThenRegrowthNeverCollides),
    ("testMixedSignClassesResetAll", openCode.testMixedSignClassesResetAll),
    ("testReplayFromStaleStateReusesIdForDedupUndercount", openCode.testReplayFromStaleStateReusesIdForDedupUndercount),
    ("testCostZeroWithTokensIsAmbiguousNotFree", openCode.testCostZeroWithTokensIsAmbiguousNotFree),
    ("testCostRegressionResetsIndependentlyTokensStillEmit", openCode.testCostRegressionResetsIndependentlyTokensStillEmit),
    ("testCostOnlyRegressionPersistsResetBaseline", openCode.testCostOnlyRegressionPersistsResetBaseline),
    ("testAuthorizerDeniesViewOverSqliteMaster", openCode.testAuthorizerDeniesViewOverSqliteMaster),
    ("testNegativeCountersRejected", openCode.testNegativeCountersRejected),
    ("testReadOnlyOpenCreatesNoSidecarsOnCheckpointedDb", openCode.testReadOnlyOpenCreatesNoSidecarsOnCheckpointedDb),
    ("testReadOnlyOpenInUnwritableDirectoryFailsSoftOnly", openCode.testReadOnlyOpenInUnwritableDirectoryFailsSoftOnly),
    ("testLegacyFieldsDecodeStrictly", openCode.testLegacyFieldsDecodeStrictly),
    ("testMalformedModelJSON", openCode.testMalformedModelJSON),
    ("testMissingColumnFailsSoft", openCode.testMissingColumnFailsSoft),
    ("testAuthorizerDeniesDecoyViewOverCredentials", openCode.testAuthorizerDeniesDecoyViewOverCredentials),
    ("testBusyDatabaseFailsSoft", openCode.testBusyDatabaseFailsSoft),
    ("testWatchFilesExactAndNoDirectoryRoots", openCode.testWatchFilesExactAndNoDirectoryRoots),
    ("testZeroTokenSessionEmitsNothing", openCode.testZeroTokenSessionEmitsNothing),
    ("testCustomDbLocationDisclosesCustom", openCode.testCustomDbLocationDisclosesCustom),
    ("testNewFieldsCodableRoundTripAndTolerantDecode", openCode.testNewFieldsCodableRoundTripAndTolerantDecode),
    ("testPricingPrecedenceProviderReportedCost", openCode.testPricingPrecedenceProviderReportedCost),
])

let colabCredits = ColabCreditsTests()
runSuite("ColabCreditsTests", [
    ("testParseHappyPath", colabCredits.testParseHappyPath),
    ("testParseFailClosed", colabCredits.testParseFailClosed),
    ("testPresentationSuccessAndStale", colabCredits.testPresentationSuccessAndStale),
    ("testPresentationErrors", colabCredits.testPresentationErrors),
    ("testFetcherInjectedRun", colabCredits.testFetcherInjectedRun),
    ("testFetcherMissingBinaryNeverSpawns", colabCredits.testFetcherMissingBinaryNeverSpawns),
])

let openRouter = OpenRouterCreditsTests()
runSuite("OpenRouterCreditsTests", [
    ("testKeyParserHappyPathAndForeignEntriesIgnored", openRouter.testKeyParserHappyPathAndForeignEntriesIgnored),
    ("testKeyParserRefusals", openRouter.testKeyParserRefusals),
    ("testRequestShape", openRouter.testRequestShape),
    ("testRedirectAlwaysRefusedAndTrustedResponseHost", openRouter.testRedirectAlwaysRefusedAndTrustedResponseHost),
    ("testParseResponseHappyPath", openRouter.testParseResponseHappyPath),
    ("testParseResponseNarrowAndFailClosed", openRouter.testParseResponseNarrowAndFailClosed),
    ("testSnapshotRemainingIsSignedAndFractionClampsGeometryOnly", openRouter.testSnapshotRemainingIsSignedAndFractionClampsGeometryOnly),
    ("testMoneyAndAgeFormatting", openRouter.testMoneyAndAgeFormatting),
    ("testPresentationFreshSuccess", openRouter.testPresentationFreshSuccess),
    ("testPresentationStaleByAge", openRouter.testPresentationStaleByAge),
    ("testPresentationFailedAttemptKeepsAgedValueHonestly", openRouter.testPresentationFailedAttemptKeepsAgedValueHonestly),
    ("testPresentationErrorStatesWithoutSnapshot", openRouter.testPresentationErrorStatesWithoutSnapshot),
    ("testPresentationZeroCreditsNeverRendersZeroOfZero", openRouter.testPresentationZeroCreditsNeverRendersZeroOfZero),
    ("testPresentationFailedAfterZeroCreditsShowsFailureNotZeroClaim", openRouter.testPresentationFailedAfterZeroCreditsShowsFailureNotZeroClaim),
    ("testPresentationStaleBoundaryAt30Minutes", openRouter.testPresentationStaleBoundaryAt30Minutes),
    ("testFetchGateSingleFlightAndGenerationSemantics", openRouter.testFetchGateSingleFlightAndGenerationSemantics),
    ("testPresentationOverspendShowsHonestNegative", openRouter.testPresentationOverspendShowsHonestNegative),
])

let dashShareSafety = DashboardShareSafetyTests()
runSuite("DashboardShareSafetyTests", [
    ("testShareSafeDataQualityRedactsRawPathsAndErrors", dashShareSafety.testShareSafeDataQualityRedactsRawPathsAndErrors),
    ("testShareSafeErrorNeverShowsRawAndNilWhenClean", dashShareSafety.testShareSafeErrorNeverShowsRawAndNilWhenClean),
])

let dataIntegrityRead = DataIntegrityReadTests()
runSuite("DataIntegrityReadTests", [
    ("testUnreadableLedgerIsPoisonedNotEmpty", dataIntegrityRead.testUnreadableLedgerIsPoisonedNotEmpty),
    ("testMalformedLedgerPoisonedAndPreserved", dataIntegrityRead.testMalformedLedgerPoisonedAndPreserved),
    ("testValidLedgerWithTornTailNotPoisoned", dataIntegrityRead.testValidLedgerWithTornTailNotPoisoned),
    ("testScanStateReadOrThrowTriState", dataIntegrityRead.testScanStateReadOrThrowTriState),
    ("testUnreadableStoredLimitsAreNotOverwritten", dataIntegrityRead.testUnreadableStoredLimitsAreNotOverwritten),
    ("testAppendWriteFailureChangesNothing", dataIntegrityRead.testAppendWriteFailureChangesNothing),
    ("testFailedExpiryDeletionKeepsEverything", dataIntegrityRead.testFailedExpiryDeletionKeepsEverything),
])

let diRefresh = DataIntegrityRefreshTests()
runSuite("DataIntegrityRefreshTests", [
    ("testEmptyScanKeepsHistory", diRefresh.testEmptyScanKeepsHistory),
    ("testStrictDiskAdoptionOfScanState", diRefresh.testStrictDiskAdoptionOfScanState),
    ("testAppendAfterForeignWriteStoresAnIdOnce", diRefresh.testAppendAfterForeignWriteStoresAnIdOnce),
    ("testIdOfUnreadableLineCanBeStoredOnceWhenReadFromItsLog", diRefresh.testIdOfUnreadableLineCanBeStoredOnceWhenReadFromItsLog),
    ("testRefreshAppliesRetentionCutoff", diRefresh.testRefreshAppliesRetentionCutoff),
])

let diLedger = DataIntegrityLedgerTests()
runSuite("DataIntegrityLedgerTests", [
    ("testQualityNotesShareSafeAndHonest", diLedger.testQualityNotesShareSafeAndHonest),
    ("testEmptyOldLedgerMeansReadingTheLogsAgain", diLedger.testEmptyOldLedgerMeansReadingTheLogsAgain),
    ("testValidRowsWithCorruptMiddleRowStayHealthy", diLedger.testValidRowsWithCorruptMiddleRowStayHealthy),
])

// #48 Option C binding matrix(pivot comment 5120184667 §6)。SPEC 測試:gate 已於
// 2026-08-01 接線,全數案例必須綠燈(歷史:落地前 13 案例紅燈為紅燈優先證明)。
// #64 durable-commit crash matrix(PLAN-v1 §5 preregistered;C7 注入 + C1–C3 構造 + 順序/等價鎖)。
// #49 R4 replay/idempotence characterization(PLAN-v1 phase 2;現行 engine,零產品碼改動)。
let l49 = Limit49CharacterizationTests()
runSuite("Limit49CharacterizationTests", [
    ("testReplayFullBatchEmitsNoTransitionsAndPreservesStore", l49.testReplayFullBatchEmitsNoTransitionsAndPreservesStore),
    ("testCrossProviderSharedStoreReplayConverges", l49.testCrossProviderSharedStoreReplayConverges),
    ("testRolloverReplayWithinRecencyDoesNotRecelebrate", l49.testRolloverReplayWithinRecencyDoesNotRecelebrate),
    ("testRow1FailedSaveKeepsTheOldState", l49.testRow1FailedSaveKeepsTheOldState),
    ("testRow7CoordinatorHoldsWatermarkWhenLimitsCommitFails", l49.testRow7CoordinatorHoldsWatermarkWhenLimitsCommitFails),
    ("testRow9DerivedSaveFailureIsLoudButNonblocking", l49.testRow9DerivedSaveFailureIsLoudButNonblocking),
    ("testAM1FailedIngestStateNeverLaunderedByDerivedSave", l49.testAM1FailedIngestStateNeverLaunderedByDerivedSave),
    ("testAM3SweepMarkerDurableBeforeResetDelivery", l49.testAM3SweepMarkerDurableBeforeResetDelivery),
    ("testAM6InjectedAFailureNotLaunderedByBCommit", l49.testAM6InjectedAFailureNotLaunderedByBCommit),
    ("testAM7DerivedFailureDoesNotInvalidateDurableIngest", l49.testAM7DerivedFailureDoesNotInvalidateDurableIngest),
    ("testAM8DerivedErrorAccumulatesUntilCycleReset", l49.testAM8DerivedErrorAccumulatesUntilCycleReset),
])

// #49 Plan v2 preregistered(I1–I4;cases 9/10 = AM-5/AM-6 既有 lock)。
let l49v2 = Limit49V2Tests()
runSuite("Limit49V2Tests", [
    ("testV2C3DecreaseEndingBatchReplayIdempotent", l49v2.testV2C3DecreaseEndingBatchReplayIdempotent),
    ("testV2C4TemporalAuthoritySixCases", l49v2.testV2C4TemporalAuthoritySixCases),
])

// #83 A′ red-first(PLAN-v2 §5 CE + §3.4 rows + §3.3 bump + R7;owner GO 2026-08-14)。
let l49v3 = Limit49V3Tests()
runSuite("Limit49V3Tests", [
    ("testV3ChangedReadingsCommitAndReplayWritesNothing", l49v3.testV3ChangedReadingsCommitAndReplayWritesNothing),
    ("testV3MarksStoredAfterLimitsCommit", l49v3.testV3MarksStoredAfterLimitsCommit),
    ("testV3Row7ScanStateLossOrdinaryNoHistoricalReplay", l49v3.testV3Row7ScanStateLossOrdinaryNoHistoricalReplay),
    ("testV3EmptyMarksAreNotFirstContactAgain", l49v3.testV3EmptyMarksAreNotFirstContactAgain),
    ("testV3U3FoldRolloverFiresOfficialReset", l49v3.testV3U3FoldRolloverFiresOfficialReset),
    ("testV3U4FirstContactUsesFullFold", l49v3.testV3U4FirstContactUsesFullFold),
    ("testV3W2NilBoundaryRolloverFiresOfficialReset", l49v3.testV3W2NilBoundaryRolloverFiresOfficialReset),
    ("testV3G2FreshOfficialExpiryFiresOnSweep", l49v3.testV3G2FreshOfficialExpiryFiresOnSweep),
])

// #50 protocol v3 ground truth(第一批)。
let oc50gt = OpenCode50GroundTruthTests()
runSuite("OpenCode50GroundTruthTests", [
    ("testRetentionThenMarkLossMustNotRecount", oc50gt.testRetentionThenMarkLossMustNotRecount),
    ("testMarkLossWithoutCompactionMustNotRecountAndMustCountNewGrowth", oc50gt.testMarkLossWithoutCompactionMustNotRecountAndMustCountNewGrowth),
    ("testCrossProcessMustDeriveFromDurableAuthority", oc50gt.testCrossProcessMustDeriveFromDurableAuthority),
    ("testCursorMustNotHideRollback", oc50gt.testCursorMustNotHideRollback),
])

// #50 authority load contract(D)。
let oc50auth = OpenCode50AuthorityTests()
runSuite("OpenCode50AuthorityTests", [
    ("testValidAuthorityLoads", oc50auth.testValidAuthorityLoads),
    ("testAbsentFileIsAbsentNotRejected", oc50auth.testAbsentFileIsAbsentNotRejected),
    ("testIntegrityMismatchOnRecordOmissionRejected", oc50auth.testIntegrityMismatchOnRecordOmissionRejected),
    ("testD1NegativeCountersRejected", oc50auth.testD1NegativeCountersRejected),
    ("testD1bOverSaneCapCountersRejected", oc50auth.testD1bOverSaneCapCountersRejected),
    ("testD2NonPositiveEpochRejected", oc50auth.testD2NonPositiveEpochRejected),
    ("testD3PendingTargetBelowPreviousRejected", oc50auth.testD3PendingTargetBelowPreviousRejected),
    ("testD3bPendingPreviousMismatchRejected", oc50auth.testD3bPendingPreviousMismatchRejected),
    ("testD3cPendingEpochMismatchRejected", oc50auth.testD3cPendingEpochMismatchRejected),
    ("testD3dPendingEventInconsistentWithTransitionRejected", oc50auth.testD3dPendingEventInconsistentWithTransitionRejected),
    ("testUnparseableIncarnationKeyRejected", oc50auth.testUnparseableIncarnationKeyRejected),
    ("testEpochAtIntMaxIsRejectedNotTrapped", oc50auth.testEpochAtIntMaxIsRejectedNotTrapped),
    ("testCensusBoundaryTamperIsRejectedByDigest", oc50auth.testCensusBoundaryTamperIsRejectedByDigest),
    ("testX3NonPositiveCensusBoundaryRejected", oc50auth.testX3NonPositiveCensusBoundaryRejected),
    ("testX5PendingIdMutationRejectedEvenWithRecomputedDigest", oc50auth.testX5PendingIdMutationRejectedEvenWithRecomputedDigest),
    ("testX5PendingCostTransitionWithoutProviderCostRejected", oc50auth.testX5PendingCostTransitionWithoutProviderCostRejected),
])

// #50 acceptance evidence。
let oc50acc = OpenCode50AcceptanceTests()
runSuite("OpenCode50AcceptanceTests", [
    ("testRebaselineNeedsAnImportedLedger", oc50acc.testRebaselineNeedsAnImportedLedger),
    ("testFailedReadIsNotTakenAsNoEarlierUse", oc50acc.testFailedReadIsNotTakenAsNoEarlierUse),
    ("testFirstContactEstablishesZeroDeltaAndDoesNotBackfill", oc50acc.testFirstContactEstablishesZeroDeltaAndDoesNotBackfill),
    ("testA1A3SourceRowGoneRecoveryReplaysExactPreparedEvent", oc50acc.testA1A3SourceRowGoneRecoveryReplaysExactPreparedEvent),
    ("testA2LedgerAlreadyHasEventFinalizesWithoutDuplicate", oc50acc.testA2LedgerAlreadyHasEventFinalizesWithoutDuplicate),
    ("testA4ExpiredPendingFinalizesWithoutResurrection", oc50acc.testA4ExpiredPendingFinalizesWithoutResurrection),
    ("testRetentionCutoffBoundariesMatchCompaction", oc50acc.testRetentionCutoffBoundariesMatchCompaction),
    ("testB2bMissingKnownAuthorityFailsClosed", oc50acc.testB2bMissingKnownAuthorityFailsClosed),
    ("testB2cAbsentAuthorityWithPriorEvidenceFailsClosed", oc50acc.testB2cAbsentAuthorityWithPriorEvidenceFailsClosed),
    ("testLegacyRefreshUsageRemainsProductionUnreachable", oc50acc.testLegacyRefreshUsageRemainsProductionUnreachable),
    ("testR1LegacyEvidenceWithoutAuthorityFailsClosedAndNamesRecovery", oc50acc.testR1LegacyEvidenceWithoutAuthorityFailsClosedAndNamesRecovery),
    ("testR1cRawOnlyLedgerEvidenceAloneStillBlocksZeroDelta", oc50acc.testR1cRawOnlyLedgerEvidenceAloneStillBlocksZeroDelta),
    ("testR1dOnlyExpiredHistoryStartsAtCurrentCounters", oc50acc.testR1dOnlyExpiredHistoryStartsAtCurrentCounters),
    ("testR2ExplicitRebaselineEstablishesCurrentCountersAndCountsOnlyLaterGrowth", oc50acc.testR2ExplicitRebaselineEstablishesCurrentCountersAndCountsOnlyLaterGrowth),
    ("testR5RebaselineWithUnavailableSourceFailsWithoutMutation", oc50acc.testR5RebaselineWithUnavailableSourceFailsWithoutMutation),
    ("testR6RebaselineDurableWriteFailureLeavesPreviousAuthority", oc50acc.testR6RebaselineDurableWriteFailureLeavesPreviousAuthority),
    ("testR9RebaselineOnHealthyAuthorityIsAllowed", oc50acc.testR9RebaselineOnHealthyAuthorityIsAllowed),
    ("testReproGrokF1EmptySourceMaterializesAuthorityDefeatingZeroDeltaFirstContact", oc50acc.testReproGrokF1EmptySourceMaterializesAuthorityDefeatingZeroDeltaFirstContact),
    ("testReproLunaF1RebaselineErasesPendingAndLeadsLedger", oc50acc.testReproLunaF1RebaselineErasesPendingAndLeadsLedger),
])

// #50 owner-approved contract matrix(oracle)。
let oc50cm = OpenCode50ContractMatrixTests()
runSuite("OpenCode50ContractMatrixTests", [
    ("testC1FirstEverEstablishmentIsZeroDelta", oc50cm.testC1FirstEverEstablishmentIsZeroDelta),
    ("testC2IncarnationCreatedAfterCensusBoundaryCountsFirstWindow", oc50cm.testC2IncarnationCreatedAfterCensusBoundaryCountsFirstWindow),
    ("testC3IncarnationOlderThanBoundaryWithoutAnchorFailsClosed", oc50cm.testC3IncarnationOlderThanBoundaryWithoutAnchorFailsClosed),
    ("testC4EventIdsAreIndependentAcrossIncarnations", oc50cm.testC4EventIdsAreIndependentAcrossIncarnations),
    ("testC5RebaselineNeverDiscardsOutstandingPending", oc50cm.testC5RebaselineNeverDiscardsOutstandingPending),
    ("testC5bRebaselineFailsWhenPendingCannotSettle", oc50cm.testC5bRebaselineFailsWhenPendingCannotSettle),
    ("testC6RebaselinePreservesUnobservedAnchors", oc50cm.testC6RebaselinePreservesUnobservedAnchors),
    ("testC7OverflowingPendingTokensRejectAuthorityWithoutTrapping", oc50cm.testC7OverflowingPendingTokensRejectAuthorityWithoutTrapping),
    ("testC8PostRenameDirSyncFailureIsOutcomeUnknown", oc50cm.testC8PostRenameDirSyncFailureIsOutcomeUnknown),
    ("testC9ExplicitProviderCostSuppressesRegistryFallback", oc50cm.testC9ExplicitProviderCostSuppressesRegistryFallback),
    ("testReproGrokR2F1ZeroFirstWindowIncarnationLosesAnchor", oc50cm.testReproGrokR2F1ZeroFirstWindowIncarnationLosesAnchor),
    ("testF1ZeroWindowAnchorPersistsAcrossRefreshesThenCountsExactlyOnce", oc50cm.testF1ZeroWindowAnchorPersistsAcrossRefreshesThenCountsExactlyOnce),
    ("testR6CostPrecedenceReachesConsumerCostResult", oc50cm.testR6CostPrecedenceReachesConsumerCostResult),
    ("testF4EpochAtAdvanceBoundFailsClosedWithoutTrapping", oc50cm.testF4EpochAtAdvanceBoundFailsClosedWithoutTrapping),
    ("testF2RefreshOutcomeUnknownHaltsAccountingUntilReconciledThenCountsOnce", oc50cm.testF2RefreshOutcomeUnknownHaltsAccountingUntilReconciledThenCountsOnce),
    ("testF5RebaselineAdvancesBoundarySoLaterNewSessionsCountFirstWindow", oc50cm.testF5RebaselineAdvancesBoundarySoLaterNewSessionsCountFirstWindow),
    ("testF5BoundaryNeverRegressesOnLaterCensus", oc50cm.testF5BoundaryNeverRegressesOnLaterCensus),
    ("testX1FreshProcessConfirmsAuthorityDurabilityBeforeAnyLedgerAppend", oc50cm.testX1FreshProcessConfirmsAuthorityDurabilityBeforeAnyLedgerAppend),
    ("testX2ConsecutiveCostOnlyChangesEachCountExactlyOnce", oc50cm.testX2ConsecutiveCostOnlyChangesEachCountExactlyOnce),
    ("testX3NegativeBoundaryFailsClosedWithoutBackfill", oc50cm.testX3NegativeBoundaryFailsClosedWithoutBackfill),
    ("testX4IdentityInvalidRowBlocksBoundaryButNotValidRows", oc50cm.testX4IdentityInvalidRowBlocksBoundaryButNotValidRows),
    ("testEmptySourceCensusSucceedsAndAdvancesBoundary", oc50cm.testEmptySourceCensusSucceedsAndAdvancesBoundary),
    ("testR4ACostRollbackBumpsEpochSoRepeatedCostTransitionCounts", oc50cm.testR4ACostRollbackBumpsEpochSoRepeatedCostTransitionCounts),
    ("testR4ASimultaneousTokenAndCostRollbackBumpsEpochExactlyOnce", oc50cm.testR4ASimultaneousTokenAndCostRollbackBumpsEpochExactlyOnce),
    ("testR4BEmptySessionIdExcludedFromCensusAndBoundaryHeld", oc50cm.testR4BEmptySessionIdExcludedFromCensusAndBoundaryHeld),
    ("testR4BRebaselineRefusesEmptySessionIdAndLeavesAuthorityUntouched", oc50cm.testR4BRebaselineRefusesEmptySessionIdAndLeavesAuthorityUntouched),
    ("testR5ASubEpsilonCostDecreaseIsRollback", oc50cm.testR5ASubEpsilonCostDecreaseIsRollback),
    ("testR5ASubEpsilonPositiveCostOnlyGrowthCounts", oc50cm.testR5ASubEpsilonPositiveCostOnlyGrowthCounts),
    ("testR5AExactlyEqualCostIsNeitherGrowthNorRollback", oc50cm.testR5AExactlyEqualCostIsNeitherGrowthNorRollback),
    ("testS6PersistedSubEpsilonPendingSurvivesFreshProcessValidationAndRecovers", oc50cm.testS6PersistedSubEpsilonPendingSurvivesFreshProcessValidationAndRecovers),
])

// P0-B design v3.3 red-first(classifier unification;RamP0BTests.swift)。
let classifierUnification = ClassifierUnificationTests()
runSuite("ClassifierUnificationTests", [
    ("testGapTimestampLinesAreRawOnlyNotTyped", classifierUnification.testGapTimestampLinesAreRawOnlyNotTyped),
    ("testAllGapFileFailsClosedAsPoisoned", classifierUnification.testAllGapFileFailsClosedAsPoisoned),
    ("testConverseAndFractionalClassificationPinned", classifierUnification.testConverseAndFractionalClassificationPinned),
    ("testRawOnlyProviderEvidencePreserved", classifierUnification.testRawOnlyProviderEvidencePreserved),
    ("testSelfWrittenRoundTripAllTyped", classifierUnification.testSelfWrittenRoundTripAllTyped),
])

let retentionVisibility = RetentionVisibilityTests()
runSuite("RetentionVisibilityTests", [
    ("testBoundaryThreePointsFourWayAgreement", retentionVisibility.testBoundaryThreePointsFourWayAgreement),
    ("testExpiredPhysicalInvisibleToProductButVisibleToO4", retentionVisibility.testExpiredPhysicalInvisibleToProductButVisibleToO4),
    ("testClampToRetainedGeometry", retentionVisibility.testClampToRetainedGeometry),
])

let reportedLimits = ReportedLimitFieldTests()
runSuite("ReportedLimitFieldTests", [
    ("testPrecedence_CollisionCases", reportedLimits.testPrecedence_CollisionCases),
    ("testPrecedence_ExhaustiveInputProductIsTotalAndSingleRule", reportedLimits.testPrecedence_ExhaustiveInputProductIsTotalAndSingleRule),
    ("testPrecedence_DeriveIgnoresNonEnumeratedWindowFields", reportedLimits.testPrecedence_DeriveIgnoresNonEnumeratedWindowFields),
    ("testProvenance_SynthesizedPostResetZeroIsNeverProvided", reportedLimits.testProvenance_SynthesizedPostResetZeroIsNeverProvided),
    ("testProvenance_EstimatedPercentIsNeverProvided", reportedLimits.testProvenance_EstimatedPercentIsNeverProvided),
    ("testProvenance_StaleReadingStaysProvidedWithStaleConfidence", reportedLimits.testProvenance_StaleReadingStaysProvidedWithStaleConfidence),
    ("testCapability_NotProvidedBeatsResidualValue", reportedLimits.testCapability_NotProvidedBeatsResidualValue),
    ("testCapability_KindOutsideDeclaredWindowsIsNotProvided", reportedLimits.testCapability_KindOutsideDeclaredWindowsIsNotProvided),
    ("testCapability_NilIsUnknownCapability", reportedLimits.testCapability_NilIsUnknownCapability),
    ("testCapability_ProvidesWindowsAreNonEmpty", reportedLimits.testCapability_ProvidesWindowsAreNonEmpty),
    ("testCue_FollowsSourceHealthAndOnlyDecoratesProvided", reportedLimits.testCue_FollowsSourceHealthAndOnlyDecoratesProvided),
    ("testInvariant_NoStateOtherThanProvidedCarriesPercent", reportedLimits.testInvariant_NoStateOtherThanProvidedCarriesPercent),
    ("testVocabulary_NonProvidedStatesCarryNoGaugeOrPercent", reportedLimits.testVocabulary_NonProvidedStatesCarryNoGaugeOrPercent),
    ("testVocabulary_StaleWithoutResetKeepsStaleMarker", reportedLimits.testVocabulary_StaleWithoutResetKeepsStaleMarker),
    ("testVocabulary_InjectedNowControlsRelativeReset", reportedLimits.testVocabulary_InjectedNowControlsRelativeReset),
    ("testVocabulary_ResetAtEqualsNowRendersResetsInNow", reportedLimits.testVocabulary_ResetAtEqualsNowRendersResetsInNow),
    ("testCarrier_DerivesEachWindowFromItsOwnState", reportedLimits.testCarrier_DerivesEachWindowFromItsOwnState),
    ("testSmoke_ProviderWindowSituationMatrix", reportedLimits.testSmoke_ProviderWindowSituationMatrix),
    ("testDashboard_AssemblesReportedLimitsWiringPerProvider", reportedLimits.testDashboard_AssemblesReportedLimitsWiringPerProvider),
    ("testDashboard_SourceHealthWiringSurfacesUnhealthy", reportedLimits.testDashboard_SourceHealthWiringSurfacesUnhealthy),
    ("testDashboard_ClaudePercentUnavailableNoteOnlyWithRecentEvent", reportedLimits.testDashboard_ClaudePercentUnavailableNoteOnlyWithRecentEvent),
])

// Usage-M2a / M0-3 — provider-scoped unattributed contract + per-model breakdown.
let unattributed = UnattributedModelTests()
runSuite("UnattributedModelTests", [
    // Layer A — pin-current (green on main; rewritten on landing to show the flip)
    ("testPinCurrent_NilModelRowsAreAggregatedUnderMagicUnknownKey", unattributed.testPinCurrent_NilModelRowsAreAggregatedUnderMagicUnknownKey),
    ("testPinCurrent_NilModelCostIsUnpricedNotZeroTokens", unattributed.testPinCurrent_NilModelCostIsUnpricedNotZeroTokens),
    ("testPinCurrent_TopModelReportsMagicStringWhenUnattributedDominates", unattributed.testPinCurrent_TopModelReportsMagicStringWhenUnattributedDominates),
    // Layer B — target contract (5 M0-3 clauses)
    ("testUnattributed_NoSilentDrop_PerModelSumEqualsProviderTotal", unattributed.testUnattributed_NoSilentDrop_PerModelSumEqualsProviderTotal),
    ("testUnattributed_NoGuessing_SameFileNeighbourDoesNotAbsorbNilRows", unattributed.testUnattributed_NoGuessing_SameFileNeighbourDoesNotAbsorbNilRows),
    ("testUnattributed_ProviderScopedBuckets_NeverMergeAcrossProviders", unattributed.testUnattributed_ProviderScopedBuckets_NeverMergeAcrossProviders),
    ("testUnattributed_ExplicitAttributionReplacesMagicString", unattributed.testUnattributed_ExplicitAttributionReplacesMagicString),
    ("testUnattributed_TokensCountedCostUnavailable", unattributed.testUnattributed_TokensCountedCostUnavailable),
])

let modelBreakdownM2a = ModelBreakdownM2aTests()
runSuite("ModelBreakdownM2aTests", [
    ("testM2a_ExactModelIds_Fable5NotMergedWithFable51", modelBreakdownM2a.testM2a_ExactModelIds_Fable5NotMergedWithFable51),
    ("testM2a_ExactModelIds_SlashModelIdDoesNotCollide", modelBreakdownM2a.testM2a_ExactModelIds_SlashModelIdDoesNotCollide),
    ("testM2a_UnattributedNotListedAsPseudoModelInPricingSettings", modelBreakdownM2a.testM2a_UnattributedNotListedAsPseudoModelInPricingSettings),
    ("testM2a_GlobalModelTokenSumEqualsProviderTotal", modelBreakdownM2a.testM2a_GlobalModelTokenSumEqualsProviderTotal),
    ("testM2a_DeterministicOrdering_TotalOrderStableAcrossRuns", modelBreakdownM2a.testM2a_DeterministicOrdering_TotalOrderStableAcrossRuns),
    ("testM2a_InOutCacheTotalConservation", modelBreakdownM2a.testM2a_InOutCacheTotalConservation),
    ("testM2a_CostPartialAndUnavailable", modelBreakdownM2a.testM2a_CostPartialAndUnavailable),
    ("testM2a_UnattributedWithProviderCostIsPriced", modelBreakdownM2a.testM2a_UnattributedWithProviderCostIsPriced),
    ("testM2a_ProjectionCarriesNoProviderLimitPercent", modelBreakdownM2a.testM2a_ProjectionCarriesNoProviderLimitPercent),
    ("testM2a_GrokRowsAreSessionLevel_InputExcludesCache", modelBreakdownM2a.testM2a_GrokRowsAreSessionLevel_InputExcludesCache),
    ("testM2a_ProjectTableTopModelIsRedacted", modelBreakdownM2a.testM2a_ProjectTableTopModelIsRedacted),
    // impl-xcheck r1 clearing additions (tie-breaks, aggregation collision, canonical id, report topModel)
    ("testM2a_DeterministicOrdering_TieBreaks", modelBreakdownM2a.testM2a_DeterministicOrdering_TieBreaks),
    ("testM2a_SlashAndEmptyIdAggregationCollisionFree", modelBreakdownM2a.testM2a_SlashAndEmptyIdAggregationCollisionFree),
    ("testM2a_RowIdIsCanonicalEqualityConsistent", modelBreakdownM2a.testM2a_RowIdIsCanonicalEqualityConsistent),
    ("testM2a_ReportTopModelEmptyIdRendersClosedLabel", modelBreakdownM2a.testM2a_ReportTopModelEmptyIdRendersClosedLabel),
])

// Usage-M2b — project → provider → model drill-down (design §3/§9.3/§10/§11/§12, frozen v0.7).
let projectModelBreakdownM2b = ProjectModelBreakdownM2bTests()
runSuite("ProjectModelBreakdownM2bTests", [
    ("testM2b_ProjectModelTokenSumEqualsProjectTotal", projectModelBreakdownM2b.testM2b_ProjectModelTokenSumEqualsProjectTotal),
    ("testM2b_ProjectModelUsesSameRowSemanticsAsGlobal", projectModelBreakdownM2b.testM2b_ProjectModelUsesSameRowSemanticsAsGlobal),
    ("testM2b_UnattributedPerProjectProviderScoped", projectModelBreakdownM2b.testM2b_UnattributedPerProjectProviderScoped),
    ("testM2b_ProjectionBuiltOncePerPage_NotPerHover", projectModelBreakdownM2b.testM2b_ProjectionBuiltOncePerPage_NotPerHover),
    ("testM2b_DeterministicCrossProviderOrderingAndTop12Selection", projectModelBreakdownM2b.testM2b_DeterministicCrossProviderOrderingAndTop12Selection),
    ("testM2b_VisibleProviderIdentitySurvivesSameModelCrossProvider", projectModelBreakdownM2b.testM2b_VisibleProviderIdentitySurvivesSameModelCrossProvider),
    ("testM2b_PerformanceFoldsInNoExtraWalks", projectModelBreakdownM2b.testM2b_PerformanceFoldsInNoExtraWalks),
])

// Usage-M3 B — standalone Models tab: dedicated 1-walk projection + own cache slot + own range + seq-guarded reload;
// Projects drops to 2 walks and keeps projectModels (A1 hover source). Red-first A–J.
let modelPageM3B = ModelPageM3BTests()
runSuite("ModelPageM3BTests", [
    ("testM3B_ModelPageExactlyOneWalkAndRowSumConservation", modelPageM3B.testM3B_ModelPageExactlyOneWalkAndRowSumConservation),
    ("testM3B_ProjectPageExactlyTwoWalks", modelPageM3B.testM3B_ProjectPageExactlyTwoWalks),
    ("testM3B_SameEffectiveKeyNoExtraWalk", modelPageM3B.testM3B_SameEffectiveKeyNoExtraWalk),
    ("testM3B_RevisionChangeInvalidates", modelPageM3B.testM3B_RevisionChangeInvalidates),
    ("testM3B_PricingStampChangeInvalidates", modelPageM3B.testM3B_PricingStampChangeInvalidates),
    ("testM3B_DifferentEffectiveRangeInvalidates", modelPageM3B.testM3B_DifferentEffectiveRangeInvalidates),
    ("testM3B_NormalizationBeforeCacheKeyIdentity", modelPageM3B.testM3B_NormalizationBeforeCacheKeyIdentity),
    ("testM3B_StaleOlderReloadCompletionCannotReplaceNewer", modelPageM3B.testM3B_StaleOlderReloadCompletionCannotReplaceNewer),
    ("testM3B_ModelsRangeIndependentFromProjectsRange", modelPageM3B.testM3B_ModelsRangeIndependentFromProjectsRange),
    ("testM3B_ProjectPageStillProducesProjectModelsForA1Hover", modelPageM3B.testM3B_ProjectPageStillProducesProjectModelsForA1Hover),
])

// Appearance V1:UsageCore 語意(偏好解碼 / 映射 / 徽章墨色 / 系統外觀讀取)+ app target 接線 source guard。
let appearance = AppearanceTests()
runSuite("AppearanceTests", [
    ("testMissingAppearanceDecodesAsSystem", appearance.testMissingAppearanceDecodesAsSystem),
    ("testUnknownAppearanceFailsSoftToSystemWithoutPoisoningSiblings", appearance.testUnknownAppearanceFailsSoftToSystemWithoutPoisoningSiblings),
    ("testWrongTypeOrNullAppearanceFailsSoftToSystem", appearance.testWrongTypeOrNullAppearanceFailsSoftToSystem),
    ("testValidAppearanceRoundTrips", appearance.testValidAppearanceRoundTrips),
    ("testRawValuesDisplayNamesAndCaseOrder", appearance.testRawValuesDisplayNamesAndCaseOrder),
    ("testPreferenceToAppearanceNameMapping", appearance.testPreferenceToAppearanceNameMapping),
    ("testBadgeInkFollowsInjectedSystemAppearanceOnly", appearance.testBadgeInkFollowsInjectedSystemAppearanceOnly),
    ("testOutOfRangeRGBHexValuesDecodeAsNilWithoutPoisoningSibling", appearance.testOutOfRangeRGBHexValuesDecodeAsNilWithoutPoisoningSibling),
    ("testTranslucentSeedColorsFlattenOverBackground", appearance.testTranslucentSeedColorsFlattenOverBackground),
    ("testBadgeLabelOverrideCollapsesLineBreaksAndTabsBeforeCap", appearance.testBadgeLabelOverrideCollapsesLineBreaksAndTabsBeforeCap),
    ("testContrastRatioBoundariesAndFiniteFontFloor", appearance.testContrastRatioBoundariesAndFiniteFontFloor),
    ("testCIEDE2000SharmaPairsIncludingAchromatic", appearance.testCIEDE2000SharmaPairsIncludingAchromatic),
    ("testCustomColourResolutionIsPerAppearanceAndSeveritySafe", appearance.testCustomColourResolutionIsPerAppearanceAndSeveritySafe),
    ("testSystemAppearanceProviderResolvesThroughInjectedReader", appearance.testSystemAppearanceProviderResolvesThroughInjectedReader),
    ("testLiveProviderReadsGlobalDomainNotProcessDefaults", appearance.testLiveProviderReadsGlobalDomainNotProcessDefaults),
])

let appearanceWiring = AppearanceWiringGuardTests()
runSuite("AppearanceWiringGuardTests", [
    ("testAppSettingsUsesTolerantAppearanceDecode", appearanceWiring.testAppSettingsUsesTolerantAppearanceDecode),
    ("testAppSettingsUsesRangeCheckedRGBHexDecode", appearanceWiring.testAppSettingsUsesRangeCheckedRGBHexDecode),
    ("testCoreSettingsAndCLIHaveNoAppearanceCoupling", appearanceWiring.testCoreSettingsAndCLIHaveNoAppearanceCoupling),
    ("testMenuBarBadgeRendererIsPureAndTakesInjectedSystemAppearance", appearanceWiring.testMenuBarBadgeRendererIsPureAndTakesInjectedSystemAppearance),
    ("testAppModelRoutesLaunchAndManualChangeThroughOneApplyPath", appearanceWiring.testAppModelRoutesLaunchAndManualChangeThroughOneApplyPath),
    ("testAppHasSingleAppLevelAppearanceAssignmentAndNoPerViewBranching", appearanceWiring.testAppHasSingleAppLevelAppearanceAssignmentAndNoPerViewBranching),
    ("testMenuBarLabelInjectsSystemAppearanceIntoRenderer", appearanceWiring.testMenuBarLabelInjectsSystemAppearanceIntoRenderer),
    ("testGeneralSettingsHasSegmentedAppearancePicker", appearanceWiring.testGeneralSettingsHasSegmentedAppearancePicker),
    ("testCustomDashboardTextColorSeedsBothHexesBeforeSwitch", appearanceWiring.testCustomDashboardTextColorSeedsBothHexesBeforeSwitch),
    ("testDefaultFontScaleMatchesMacOSTextStyles", appearanceWiring.testDefaultFontScaleMatchesMacOSTextStyles),
    ("testSeedHexFlattensAlphaUnderAppAppearance", appearanceWiring.testSeedHexFlattensAlphaUnderAppAppearance),
    ("testBadgeLabelFieldKeepsTypingWhitespace", appearanceWiring.testBadgeLabelFieldKeepsTypingWhitespace),
    ("testTextColorChangeDoesNotReplaceSettingsIdentity", appearanceWiring.testTextColorChangeDoesNotReplaceSettingsIdentity),
    ("testBadgeSeverityColorsWinOverEveryInk", appearanceWiring.testBadgeSeverityColorsWinOverEveryInk),
    ("testThemeChangeKeepsDashboardViewState", appearanceWiring.testThemeChangeKeepsDashboardViewState),
])

let codexSourceB = CodexSourceBTests()
runSuite("CodexSourceBTests", [
    ("testR1_resetRegression_freshBSupersedesExpiredA", codexSourceB.testR1_resetRegression_freshBSupersedesExpiredA),
    ("testR2_freshSameWindowCorrection_BWins", codexSourceB.testR2_freshSameWindowCorrection_BWins),
    ("testR3_bUnavailable_fallsBackToA_neverZero", codexSourceB.testR3_bUnavailable_fallsBackToA_neverZero),
    ("testR4_partialB_fiveHourOnly_preservesWeeklyFallback", codexSourceB.testR4_partialB_fiveHourOnly_preservesWeeklyFallback),
    ("testR9_bFiveHourResetDoesNotDamageWeekly", codexSourceB.testR9_bFiveHourResetDoesNotDamageWeekly),
    ("testR5_windowClassificationByDuration", codexSourceB.testR5_windowClassificationByDuration),
    ("testR6_usedPercentStaysUsed", codexSourceB.testR6_usedPercentStaysUsed),
    ("testR7_malformedAndFailSoft", codexSourceB.testR7_malformedAndFailSoft),
    ("testR8_privacyNarrowDecodeExcludesForbiddenFields", codexSourceB.testR8_privacyNarrowDecodeExcludesForbiddenFields),
    ("testFetchGate_guardrails", codexSourceB.testFetchGate_guardrails),
    ("testDiscovery_envOverrideAndNotFound", codexSourceB.testDiscovery_envOverrideAndNotFound),
    ("testPlanTypeSanitize_rejectsNonLabelStrings", codexSourceB.testPlanTypeSanitize_rejectsNonLabelStrings),
    ("testPercentValidation_presentButBadWindowFailsSoftWholeReading", codexSourceB.testPercentValidation_presentButBadWindowFailsSoftWholeReading),
    ("testClassifyLine_envelopeHandling", codexSourceB.testClassifyLine_envelopeHandling),
    ("testCodexOnlyInjectionFilter_ignoresNonCodexReadings", codexSourceB.testCodexOnlyInjectionFilter_ignoresNonCodexReadings),
    ("testResetsAtBound_rejectsImplausibleEpochs", codexSourceB.testResetsAtBound_rejectsImplausibleEpochs),
    ("testDecoupledBIngest_surfacesEvenWhenSourceAFails", codexSourceB.testDecoupledBIngest_surfacesEvenWhenSourceAFails),
    ("testStaleBDoesNotClobberFreshA", codexSourceB.testStaleBDoesNotClobberFreshA),
])

// Codex helper 的異常(提早退出、讀不懂的回覆)只能讓一次抓取失敗,不能終止呼叫它的行程。
let codexHelperContainment = CodexHelperContainmentTests()
runSuite("CodexHelperContainmentTests", [
    ("testHealthyHelperHandshakeResultAndTeardown", codexHelperContainment.testHealthyHelperHandshakeResultAndTeardown),
    ("testStdinPipeReportsErrorAfterReaderIsGone", codexHelperContainment.testStdinPipeReportsErrorAfterReaderIsGone),
    ("testHelperThatStopsReadingFailsOnlyThisFetch", codexHelperContainment.testHelperThatStopsReadingFailsOnlyThisFetch),
    ("testHelperThatClosesStdinButStaysAliveTimesOut", codexHelperContainment.testHelperThatClosesStdinButStaysAliveTimesOut),
    ("testStdinProtectionFailureStartsNoHelperAndLeaksNothing", codexHelperContainment.testStdinProtectionFailureStartsNoHelperAndLeaksNothing),
    ("testProtectionIsLimitedToTheStdinPipe", codexHelperContainment.testProtectionIsLimitedToTheStdinPipe),
    ("testUnusableOutputIsAnExplicitFailure", codexHelperContainment.testUnusableOutputIsAnExplicitFailure),
    ("testEnvelopeEdgeCases", codexHelperContainment.testEnvelopeEdgeCases),
    ("testUnserializableResultIsAnExplicitFailure", codexHelperContainment.testUnserializableResultIsAnExplicitFailure),
    ("testDeeplyNestedResultNeverEndsTheProcess", codexHelperContainment.testDeeplyNestedResultNeverEndsTheProcess),
])

let reportPricingDisplay = ReportPricingDisplayTests()
runSuite("ReportPricingDisplayTests", [
    ("testOverlappingPrefixDisplaysLongestMatch_shortPrefixFirst", reportPricingDisplay.testOverlappingPrefixDisplaysLongestMatch_shortPrefixFirst),
    ("testOverlappingPrefixDisplayOrderIndependent_longPrefixFirst", reportPricingDisplay.testOverlappingPrefixDisplayOrderIndependent_longPrefixFirst),
])

let widgetSnapshot = WidgetSnapshotTests()
runSuite("WidgetSnapshotTests", [
    ("testBuilderIncludesColabCreditRowWhenEnabled", widgetSnapshot.testBuilderIncludesColabCreditRowWhenEnabled),
    ("testBuilderFiltersDisabledProviders", widgetSnapshot.testBuilderFiltersDisabledProviders),
    ("testLegacyUTCDaySnapshotIsNotTodayAfterLocalDaySwitch", widgetSnapshot.testLegacyUTCDaySnapshotIsNotTodayAfterLocalDaySwitch),
    ("testMostUrgentPicksHighestLiveWindow", widgetSnapshot.testMostUrgentPicksHighestLiveWindow),
    ("testMostUrgentTieGoesToEarlierReset", widgetSnapshot.testMostUrgentTieGoesToEarlierReset),
    ("testMostUrgentSkipsExpiredWeeklyResetWhenLiveFiveHourExists", widgetSnapshot.testMostUrgentSkipsExpiredWeeklyResetWhenLiveFiveHourExists),
    ("testMostUrgentPicksLiveFiveHourOverExpiredFiveHourReading", widgetSnapshot.testMostUrgentPicksLiveFiveHourOverExpiredFiveHourReading),
    ("testMostUrgentSkipsStaleWeeklyWhenLiveExists", widgetSnapshot.testMostUrgentSkipsStaleWeeklyWhenLiveExists),
    ("testMostUrgentNilWhenNoReadings", widgetSnapshot.testMostUrgentNilWhenNoReadings),
    ("testOtherProvidersNearCountsProvidersNotWindows", widgetSnapshot.testOtherProvidersNearCountsProvidersNotWindows),
    ("testResetTimesRoundTripAndOldJSONDecodes", widgetSnapshot.testResetTimesRoundTripAndOldJSONDecodes),
    ("testBuilderCarriesResetTimes", widgetSnapshot.testBuilderCarriesResetTimes),
    ("testLegendNamesMonthlyColumn", widgetSnapshot.testLegendNamesMonthlyColumn),
    ("testBuilderIgnoresNonFinitePercents", widgetSnapshot.testBuilderIgnoresNonFinitePercents),
    ("testBuilderMarksEstimatedFiveHour", widgetSnapshot.testBuilderMarksEstimatedFiveHour),
    ("testStaleFiveHourDoesNotBeatLivePeriodUrgency", widgetSnapshot.testStaleFiveHourDoesNotBeatLivePeriodUrgency),
    ("testBuilderOmitsUnknownConfidencePercents", widgetSnapshot.testBuilderOmitsUnknownConfidencePercents),
    ("testBuilderKeepsBothCursorQuotaRowsAfterOtherProviders", widgetSnapshot.testBuilderKeepsBothCursorQuotaRowsAfterOtherProviders),
    ("testUnknownProviderEmptyNameFallsBackToId", widgetSnapshot.testUnknownProviderEmptyNameFallsBackToId),
    ("testIsPopulatedRejectsEmptyPreviewShapedSnapshot", widgetSnapshot.testIsPopulatedRejectsEmptyPreviewShapedSnapshot),
    ("testOverrideMirrorRootIsNeverChmodded", widgetSnapshot.testOverrideMirrorRootIsNeverChmodded),
    ("testSharedMirrorRejectsSymlinkedUIDDirectory", widgetSnapshot.testSharedMirrorRejectsSymlinkedUIDDirectory),
    ("testACLAbsentErrnoClassification", widgetSnapshot.testACLAbsentErrnoClassification),
    ("testEmptyExtendedACLObjectAllowed", widgetSnapshot.testEmptyExtendedACLObjectAllowed),
    ("testRealExtendedACLIsDetectedAndCleared", widgetSnapshot.testRealExtendedACLIsDetectedAndCleared),
    ("testReadPrefersNewestPopulatedSnapshotAcrossLocations", widgetSnapshot.testReadPrefersNewestPopulatedSnapshotAcrossLocations),
    ("testReadNewestEmptySnapshotClearsStaleData", widgetSnapshot.testReadNewestEmptySnapshotClearsStaleData),
    ("testWidgetExtensionReadPrefersSupportBeforeShared", widgetSnapshot.testWidgetExtensionReadPrefersSupportBeforeShared),
    ("testStoreRoundTripInSupportPath", widgetSnapshot.testStoreRoundTripInSupportPath),
    ("testDataDirOnlyReadSkipsProductionSharedMirror", widgetSnapshot.testDataDirOnlyReadSkipsProductionSharedMirror),
    ("testEmptyMirrorOverrideKeepsDataDirIsolation", widgetSnapshot.testEmptyMirrorOverrideKeepsDataDirIsolation),
    ("testMirrorOverrideAloneSkipsAppGroupReadsAndWrites", widgetSnapshot.testMirrorOverrideAloneSkipsAppGroupReadsAndWrites),
    ("testWeeklyStaleLabelNilWhenNoAsOf", widgetSnapshot.testWeeklyStaleLabelNilWhenNoAsOf),
    ("testWeeklyStaleWhenResetPassedAndNoAsOf", widgetSnapshot.testWeeklyStaleWhenResetPassedAndNoAsOf),
    ("testFiveHourStaleAtResetBoundary", widgetSnapshot.testFiveHourStaleAtResetBoundary),
    ("testPeriodStaleDetailPastResetWithoutAsOf", widgetSnapshot.testPeriodStaleDetailPastResetWithoutAsOf),
    ("testUrgentStaleDetailFiveHourVersusWeekly", widgetSnapshot.testUrgentStaleDetailFiveHourVersusWeekly),
    ("testWeeklyStaleAtResetBoundary", widgetSnapshot.testWeeklyStaleAtResetBoundary),
    ("testWeeklyStaleLabelNilWhenNoWeeklyPercent", widgetSnapshot.testWeeklyStaleLabelNilWhenNoWeeklyPercent),
    ("testWeeklyStaleLabelTenHoursAgo", widgetSnapshot.testWeeklyStaleLabelTenHoursAgo),
    ("testWeeklyStaleLabelFutureSkew", widgetSnapshot.testWeeklyStaleLabelFutureSkew),
    ("testWeeklyStaleLabelUnderThreshold", widgetSnapshot.testWeeklyStaleLabelUnderThreshold),
    ("testWidgetSnapshotRowWeeklyAsOfJSONRoundTrip", widgetSnapshot.testWidgetSnapshotRowWeeklyAsOfJSONRoundTrip),
    ("testDuplicateProviderStatesKeepFirstRowBeforeCap", widgetSnapshot.testDuplicateProviderStatesKeepFirstRowBeforeCap),
    ("testBuilderSanitizesNonFiniteTodayCost", widgetSnapshot.testBuilderSanitizesNonFiniteTodayCost),
    ("testDuplicateNoDataStateDoesNotClaimRow", widgetSnapshot.testDuplicateNoDataStateDoesNotClaimRow),
    ("testDuplicateWithDataWinsOverNoReadingState", widgetSnapshot.testDuplicateWithDataWinsOverNoReadingState),
    ("testWidgetTodayCostTextCoversKnownAndPartialPricing", widgetSnapshot.testWidgetTodayCostTextCoversKnownAndPartialPricing),
    ("testWidgetSnapshotNewFieldsLegacyDecodeAndRoundTrip", widgetSnapshot.testWidgetSnapshotNewFieldsLegacyDecodeAndRoundTrip),
    ("testBuilderDistinguishesUnavailableFromSuccessfulZeroTokenRead", widgetSnapshot.testBuilderDistinguishesUnavailableFromSuccessfulZeroTokenRead),
    ("testBuilderCarriesUnpricedTokensAlongsideKnownCost", widgetSnapshot.testBuilderCarriesUnpricedTokensAlongsideKnownCost),
])

let claudeStaleness = ClaudeStatuslineStalenessTests()
runSuite("ClaudeStatuslineStalenessTests", [
    ("testFiveHourPastResetIsUnknownNotRecoveredZero", claudeStaleness.testFiveHourPastResetIsUnknownNotRecoveredZero),
    ("testFiveHourWithoutResetIsUnknownOnceOlderThanFiveHours", claudeStaleness.testFiveHourWithoutResetIsUnknownOnceOlderThanFiveHours),
    ("testRateLimitObservedAtUsesCapturedAtNotMtime", claudeStaleness.testRateLimitObservedAtUsesCapturedAtNotMtime),
    ("testCarriedModelScopedEntryKeepsItsOwnObservedAt", claudeStaleness.testCarriedModelScopedEntryKeepsItsOwnObservedAt),
    ("testAsOfLabelThreshold", claudeStaleness.testAsOfLabelThreshold),
    ("testWeeklyAndScopedValuesKeepValueButCarryAge", claudeStaleness.testWeeklyAndScopedValuesKeepValueButCarryAge),
    ("testWidgetRowMarksOnlyStaleClaudeWeekly", claudeStaleness.testWidgetRowMarksOnlyStaleClaudeWeekly),
])

let claudeProbe = ClaudeUsageProbeTests()
runSuite("ClaudeUsageProbeTests", [
    ("testRenderTextTurnsCursorMovesIntoSpaces", claudeProbe.testRenderTextTurnsCursorMovesIntoSpaces),
    ("testParseRealScreenLimits", claudeProbe.testParseRealScreenLimits),
    ("testParseUsesLastFrameNotCachedFirstFrame", claudeProbe.testParseUsesLastFrameNotCachedFirstFrame),
    ("testParseSessionWithNoUsageHasNoReset", claudeProbe.testParseSessionWithNoUsageHasNoReset),
    ("testParseNeverFabricates", claudeProbe.testParseNeverFabricates),
    ("testParseResetFormats", claudeProbe.testParseResetFormats),
    ("testShouldProbeOnlyWhenEverySourceIsStale", claudeProbe.testShouldProbeOnlyWhenEverySourceIsStale),
    ("testProbeLandingMergesIntoAdapterAndBeatsCarriedFable", claudeProbe.testProbeLandingMergesIntoAdapterAndBeatsCarriedFable),
    ("testDefaultLimitSourceIsOnlyTheProbeFile", claudeProbe.testDefaultLimitSourceIsOnlyTheProbeFile),
    ("testParseIgnoresLinesFromUnknownSections", claudeProbe.testParseIgnoresLinesFromUnknownSections),
    ("testUsedPercentRejectsSeparatedNumbers", claudeProbe.testUsedPercentRejectsSeparatedNumbers),
    ("testParseResetEdgeDates", claudeProbe.testParseResetEdgeDates),
    ("testRenderTextBreaksLinesOnRowMoves", claudeProbe.testRenderTextBreaksLinesOnRowMoves),
    ("testProbeEnvironmentKeepsOnlyClaudeConfigDir", claudeProbe.testProbeEnvironmentKeepsOnlyClaudeConfigDir),
    ("testFreshnessStampsUseCapturedAtThenMtime", claudeProbe.testFreshnessStampsUseCapturedAtThenMtime),
    ("testCaptureWaitsForRefreshToFinish", claudeProbe.testCaptureWaitsForRefreshToFinish),
    ("testCaptureGivesUpWhileStillRefreshing", claudeProbe.testCaptureGivesUpWhileStillRefreshing),
    ("testCaptureTeardownKillsStubbornDescendants", claudeProbe.testCaptureTeardownKillsStubbornDescendants),
    ("testCancelKillsProbeGroupAndWritesNothing", claudeProbe.testCancelKillsProbeGroupAndWritesNothing),
    ("testCaptureRejectsQuietFragmentOfRefreshingPage", claudeProbe.testCaptureRejectsQuietFragmentOfRefreshingPage),
    ("testParseResetRepeatedDSTHour", claudeProbe.testParseResetRepeatedDSTHour),
    ("testParseResetSkipsNonexistentGapTime", claudeProbe.testParseResetSkipsNonexistentGapTime),
    ("testAdapterDistrustsFutureCapturedAt", claudeProbe.testAdapterDistrustsFutureCapturedAt),
    ("testCaptureAcceptsWideSpacedPercent", claudeProbe.testCaptureAcceptsWideSpacedPercent),
    ("testCaptureGivesUpOnFloodingChild", claudeProbe.testCaptureGivesUpOnFloodingChild),
    ("testWriteLandingIsOwnerOnly", claudeProbe.testWriteLandingIsOwnerOnly),
    ("testCaptureRunsInDedicatedEmptyDirectory", claudeProbe.testCaptureRunsInDedicatedEmptyDirectory),
    ("testCaptureGateSeesPercentSplitAcrossReads", claudeProbe.testCaptureGateSeesPercentSplitAcrossReads),
])

let surf4 = SurfRound4Tests()
runSuite("SurfRound4Tests", [
    ("testCursorMonthlyWindowClampsAbsurdBillingEnd", surf4.testCursorMonthlyWindowClampsAbsurdBillingEnd),
    ("testCursorFreshQuotaIsLive", surf4.testCursorFreshQuotaIsLive),
    ("testCursorOldQuotaMarkedStaleAndLabelled", surf4.testCursorOldQuotaMarkedStaleAndLabelled),
    ("testCursorQuotaPastBillingEndDropsValue", surf4.testCursorQuotaPastBillingEndDropsValue),
    ("testCursorTokenCountersAreCapped", surf4.testCursorTokenCountersAreCapped),
    ("testAgyFetchReadsOutputLargerThanPipeBuffer", surf4.testAgyFetchReadsOutputLargerThanPipeBuffer),
    ("testAgyFetchNotStalledByDescendantHoldingStdout", surf4.testAgyFetchNotStalledByDescendantHoldingStdout),
    ("testCursorDashboardSummaryDropsExpiredValue", surf4.testCursorDashboardSummaryDropsExpiredValue),
    ("testRefreshPersistsFreshAntigravityQuota", surf4.testRefreshPersistsFreshAntigravityQuota),
    ("testWidgetSnapshotDayCheck", surf4.testWidgetSnapshotDayCheck),
])

let surf5 = SurfRound5Tests()
runSuite("SurfRound5Tests", [
    ("testMirrorReadRejectsSymlinkedRoot", surf5.testMirrorReadRejectsSymlinkedRoot),
    ("testMirrorReadRejectsRootFailingPolicy", surf5.testMirrorReadRejectsRootFailingPolicy),
    ("testAgyEpochResetTimeTreatedAsAbsentSoThirdPartyBucketsShow", surf5.testAgyEpochResetTimeTreatedAsAbsentSoThirdPartyBucketsShow),
    ("testPersistedSnapshotStripsEpochResetSoThirdPartyBucketsShow", surf5.testPersistedSnapshotStripsEpochResetSoThirdPartyBucketsShow),
    ("testLiveAgyThirdPartyResetsNormalized", surf5.testLiveAgyThirdPartyResetsNormalized),
    ("testLiveAgySaveStripsEpochFromDisk", surf5.testLiveAgySaveStripsEpochFromDisk),
    ("testAgyUnknownWindowIsSkippedNotWeekly", surf5.testAgyUnknownWindowIsSkippedNotWeekly),
    ("testCursorNullBillingEndIsSchemaBreaking", surf5.testCursorNullBillingEndIsSchemaBreaking),
])

let surf6 = SurfRound6Tests()
runSuite("SurfRound6Tests", [
    ("testColabFailureMapsNotLoggedInFromStderr", surf6.testColabFailureMapsNotLoggedInFromStderr),
    ("testColabFailureMapsAuthExpiredFromStderr", surf6.testColabFailureMapsAuthExpiredFromStderr),
    ("testColabFailureMapsTimeoutFromStderr", surf6.testColabFailureMapsTimeoutFromStderr),
    ("testColabFetchDrainsStderrWhilePrintingStdout", surf6.testColabFetchDrainsStderrWhilePrintingStdout),
    ("testColabFetchRejectsOversizedStdout", surf6.testColabFetchRejectsOversizedStdout),
    ("testColabFetchRejectsOversizedStderrOnExit1", surf6.testColabFetchRejectsOversizedStderrOnExit1),
    ("testColabFetchClassifiesTimeoutFromStderrOnExit1", surf6.testColabFetchClassifiesTimeoutFromStderrOnExit1),
])

let surf7 = SurfRound7Tests()
runSuite("SurfRound7Tests", [
    ("testMirrorRootStickyOwnedBySelf", surf7.testMirrorRootStickyOwnedBySelf),
    ("testWidgetRowEncodesWeeklyEstimatedForGrok", surf7.testWidgetRowEncodesWeeklyEstimatedForGrok),
])

let projectInspectorSelection = ProjectInspectorSelectionTests()
runSuite("ProjectInspectorSelectionTests", [
    ("testNextMovesDownInCurrentOrder", projectInspectorSelection.testNextMovesDownInCurrentOrder),
    ("testPreviousMovesUpInCurrentOrder", projectInspectorSelection.testPreviousMovesUpInCurrentOrder),
    ("testBoundariesStopWithoutWrap", projectInspectorSelection.testBoundariesStopWithoutWrap),
    ("testSingleProjectStaysPut", projectInspectorSelection.testSingleProjectStaysPut),
    ("testNilSelectionIsInert", projectInspectorSelection.testNilSelectionIsInert),
    ("testStaleOrMissingSelectionFailsClosed", projectInspectorSelection.testStaleOrMissingSelectionFailsClosed),
    ("testReorderedListUsesNewOrder", projectInspectorSelection.testReorderedListUsesNewOrder),
    ("testRetainedKeepsSurvivingSelection", projectInspectorSelection.testRetainedKeepsSurvivingSelection),
    ("testRetainedClearsRemovedSelection", projectInspectorSelection.testRetainedClearsRemovedSelection),
    ("testRetainedNeverResurrects", projectInspectorSelection.testRetainedNeverResurrects),
])

let grokIdle = GrokIdleRefreshTests()
runSuite("GrokIdleRefreshTests", [
    ("testIdenticalReReadIsUnchangedAndWritesNothing", grokIdle.testIdenticalReReadIsUnchangedAndWritesNothing),
    ("testIncumbentReReadStillCancelsPendingWindow", grokIdle.testIncumbentReReadStillCancelsPendingWindow),
    ("testIncumbentReReadStillCancelsPendingDecrease", grokIdle.testIncumbentReReadStillCancelsPendingDecrease),
    ("testReadingStampedBeforeSkippedRefreshNowApplies", grokIdle.testReadingStampedBeforeSkippedRefreshNowApplies),
    ("testIdleReReadKeepsWarningOkWhileGrokIsInUse", grokIdle.testIdleReReadKeepsWarningOkWhileGrokIsInUse),
    ("testReReadWithoutSourceTimeStillAdvances", grokIdle.testReReadWithoutSourceTimeStillAdvances),
    ("testSameSourceDifferentValueStillFolds", grokIdle.testSameSourceDifferentValueStillFolds),
    ("testCrossSecondSourceOrResetStillFolds", grokIdle.testCrossSecondSourceOrResetStillFolds),
    ("testResetDriftAndWindowLengthStillFold", grokIdle.testResetDriftAndWindowLengthStillFold),
    ("testFirstContactOfIdenticalLineStillFolds", grokIdle.testFirstContactOfIdenticalLineStillFolds),
    ("testReReadAcrossExpiryThenNewWindow", grokIdle.testReReadAcrossExpiryThenNewWindow),
    ("testIdleCoordinatorRefreshRewritesNoStateFiles", grokIdle.testIdleCoordinatorRefreshRewritesNoStateFiles),
    ("testStoredGrokFiveHourPercentIsBlankedForEverySurface", grokIdle.testStoredGrokFiveHourPercentIsBlankedForEverySurface),
    ("testGrokLogWeeklyOverflowIsFlaggedAndPercentStaysProvided", grokIdle.testGrokLogWeeklyOverflowIsFlaggedAndPercentStaysProvided),
])

let reviewFix = ReviewFixTests()
runSuite("ReviewFixTests", [
    ("testAgyLineWithoutCacheFieldKeepsBaseline", reviewFix.testAgyLineWithoutCacheFieldKeepsBaseline),
    ("testCursorRotationKeepsEveryRequestOnce", reviewFix.testCursorRotationKeepsEveryRequestOnce),
    ("testCursorRotationDuringScanLosesNothing", reviewFix.testCursorRotationDuringScanLosesNothing),
    ("testExpiredModelScopedLimitIsDropped", reviewFix.testExpiredModelScopedLimitIsDropped),
    ("testGrokEndedBillingPeriodIsUnknown", reviewFix.testGrokEndedBillingPeriodIsUnknown),
    ("testColabHugeAssignmentCountIsBadReply", reviewFix.testColabHugeAssignmentCountIsBadReply),
    ("testColabShellLookupIsBounded", reviewFix.testColabShellLookupIsBounded),
    ("testTimedOutHelperIsKilledWithDescendantIgnoringTerm", reviewFix.testTimedOutHelperIsKilledWithDescendantIgnoringTerm),
    ("testKillTreeReachesDescendantAfterParentExited", reviewFix.testKillTreeReachesDescendantAfterParentExited),
    ("testCursorStateCopiedOnlyWhenLocked", reviewFix.testCursorStateCopiedOnlyWhenLocked),
    ("testCursorAgentHostOverrideIsCustomRoot", reviewFix.testCursorAgentHostOverrideIsCustomRoot),
])

let huntCore = HuntCoreTests()
runSuite("HuntCoreTests", [
    ("testTrendsClampExpiredIntervalsToZero", huntCore.testTrendsClampExpiredIntervalsToZero),
    ("testTrendsWeekComparisonNeedsAFullPreviousWeek", huntCore.testTrendsWeekComparisonNeedsAFullPreviousWeek),
    ("testCodexLookupIgnoresBlankCodexHome", huntCore.testCodexLookupIgnoresBlankCodexHome),
    ("testDSTIntervalsUseNextLocalDay", huntCore.testDSTIntervalsUseNextLocalDay),
    ("testClassifyLineAcceptsOnlyObjectResult", huntCore.testClassifyLineAcceptsOnlyObjectResult),
    ("testWriteToExitedChildFailsWithoutKillingUs", huntCore.testWriteToExitedChildFailsWithoutKillingUs),
    ("testExitedTransportThrowsRepeatedly", huntCore.testExitedTransportThrowsRepeatedly),
])

let huntPricing = HuntPricingTests()
runSuite("HuntPricingTests", [
    ("testDayKeyIsZeroPaddedLocalDay", huntPricing.testDayKeyIsZeroPaddedLocalDay),
    ("testUserOverridePreservesWildcardRatesAndExactModelId", huntPricing.testUserOverridePreservesWildcardRatesAndExactModelId),
    ("testUserOverrideNilBaseUsesUsdDefaults", huntPricing.testUserOverrideNilBaseUsesUsdDefaults),
    ("testUserOverrideKeepsCacheWriteCostWhenReSavingDisplayedRates", huntPricing.testUserOverrideKeepsCacheWriteCostWhenReSavingDisplayedRates),
])

let huntAdapter = HuntAdapterTests()
runSuite("HuntAdapterTests", [
    ("testEmptyOrWhitespaceEnvOverridesAreIgnored", huntAdapter.testEmptyOrWhitespaceEnvOverridesAreIgnored),
    ("testClaudeScopedPercentTreatsJSONNullAsAbsent", huntAdapter.testClaudeScopedPercentTreatsJSONNullAsAbsent),
    ("testColabClassifyFailureOfflineMacOSErrors", huntAdapter.testColabClassifyFailureOfflineMacOSErrors),
    ("testColabWhichViaLoginShellUsesLastNonEmptyLine", huntAdapter.testColabWhichViaLoginShellUsesLastNonEmptyLine),
    ("testSubprocessStdInIsNullDevice", huntAdapter.testSubprocessStdInIsNullDevice),
    ("testCursorQuotaRejectsNonFiniteAndBooleansAndReadsSnakeCasePlan", huntAdapter.testCursorQuotaRejectsNonFiniteAndBooleansAndReadsSnakeCasePlan),
    ("testReportPricingTableUserWildcardBeatsLongerBuiltin", huntAdapter.testReportPricingTableUserWildcardBeatsLongerBuiltin),
    ("testStatusRendererTopProjectsNonASCIIAndLongNames", huntAdapter.testStatusRendererTopProjectsNonASCIIAndLongNames),
    ("testReportActivitySectionDSTSpringForwardSantiago", huntAdapter.testReportActivitySectionDSTSpringForwardSantiago),
    ("testClaudeScopedDisplayPropagatesStaleConfidence", huntAdapter.testClaudeScopedDisplayPropagatesStaleConfidence),
    ("testUsageCLIJSONLocalDayFormatterUsesPOSIXLocale", huntAdapter.testUsageCLIJSONLocalDayFormatterUsesPOSIXLocale),
])

let claudeMessageDedup = ClaudeMessageDedupTests()
runSuite("ClaudeMessageDedupTests", [
    ("testClaudeRepeatedLinesBecomeOneEvent", claudeMessageDedup.testClaudeRepeatedLinesBecomeOneEvent),
    ("testHistoryIsKeptWhenALogIsGone", claudeMessageDedup.testHistoryIsKeptWhenALogIsGone),
    ("testMessageSplitAcrossTwoRefreshesCountsOnce", claudeMessageDedup.testMessageSplitAcrossTwoRefreshesCountsOnce),
])

let logFiles = LogFilesTests()
runSuite("LogFilesTests", [
    ("testHiddenNamesAndFinderHiddenItems", logFiles.testHiddenNamesAndFinderHiddenItems),
    ("testLinksInsideAreNotFollowedButALinkedRootIs", logFiles.testLinksInsideAreNotFollowedButALinkedRootIs),
    ("testUnreadableSubfolderIsSkippedAndTheRestIsFound", logFiles.testUnreadableSubfolderIsSkippedAndTheRestIsFound),
    ("testFolderNamedLikeALog", logFiles.testFolderNamedLikeALog),
    ("testUnusualNames", logFiles.testUnusualNames),
    ("testMissingEmptyAndFileRoots", logFiles.testMissingEmptyAndFileRoots),
    ("testContainsStopsAtTheFirstMatch", logFiles.testContainsStopsAtTheFirstMatch),
    ("testClaudeReadsNewMovedNestedButNotHiddenLogs", logFiles.testClaudeReadsNewMovedNestedButNotHiddenLogs),
    ("testCodexReadsRolloutsOfBothFoldersOnly", logFiles.testCodexReadsRolloutsOfBothFoldersOnly),
    ("testGrokReadsOnlyUpdatesLogs", logFiles.testGrokReadsOnlyUpdatesLogs),
    ("testAntigravityReadsTranscriptsInHiddenFolders", logFiles.testAntigravityReadsTranscriptsInHiddenFolders),
    ("testCursorListsStructuredLogsOnly", logFiles.testCursorListsStructuredLogsOnly),
])

let ledgerImport = LedgerImportTests()
runSuite("LedgerImportTests", [
    ("testEveryFieldSurvives", ledgerImport.testEveryFieldSurvives),
    ("testOddLines", ledgerImport.testOddLines),
    ("testLinesAcrossTheReadChunk", ledgerImport.testLinesAcrossTheReadChunk),
    ("testProviderOfUnreadableLinesIsRemembered", ledgerImport.testProviderOfUnreadableLinesIsRemembered),
    ("testGarbageFileIsRefusedAndImportedOnceRepaired", ledgerImport.testGarbageFileIsRefusedAndImportedOnceRepaired),
    ("testDamagedLimitsStateIsLoadErrorAndPreserved", ledgerImport.testDamagedLimitsStateIsLoadErrorAndPreserved),
    ("testOldMarksNeverHideMissingEvents", ledgerImport.testOldMarksNeverHideMissingEvents),
    ("testLedgerChangesAreFollowedAndMarksResetWhenTheIndexIsLost", ledgerImport.testLedgerChangesAreFollowedAndMarksResetWhenTheIndexIsLost),
    ("testFreshInstallWithoutOldFiles", ledgerImport.testFreshInstallWithoutOldFiles),
    ("testLimitsOfEarlierVersionsAreCorrectedOnLoad", ledgerImport.testLimitsOfEarlierVersionsAreCorrectedOnLoad),
    ("testImportDoesNotKeepTheOldFileInMemory", ledgerImport.testImportDoesNotKeepTheOldFileInMemory),
    ("testAgyBecomesAntigravity", ledgerImport.testAgyBecomesAntigravity),
    ("testProviderAndProjectSurviveChangesOfWriteAccess", ledgerImport.testProviderAndProjectSurviveChangesOfWriteAccess),
    ("testMissingFolderWithoutWriteAccessIsJustEmpty", ledgerImport.testMissingFolderWithoutWriteAccessIsJustEmpty),
    ("testTwoInstancesOpeningAFreshFolderAtOnce", ledgerImport.testTwoInstancesOpeningAFreshFolderAtOnce),
    ("testImportWaitsForARunningRefresh", ledgerImport.testImportWaitsForARunningRefresh),
    ("testFailureInTheMiddleOfTheImportLeavesNothing", ledgerImport.testFailureInTheMiddleOfTheImportLeavesNothing),
])

let ledgerJournal = LedgerJournalTests()
runSuite("LedgerJournalTests", [
    ("testAppendSyncFileFailure", ledgerJournal.testAppendSyncFileFailure),
    ("testAppendSyncDirectoryFailureOnCreate", ledgerJournal.testAppendSyncDirectoryFailureOnCreate),
    ("testCrashBetweenLedgerWriteAndIndexCommit", ledgerJournal.testCrashBetweenLedgerWriteAndIndexCommit),
    ("testAppendAfterCutOffLastLine", ledgerJournal.testAppendAfterCutOffLastLine),
    ("testCorruptOrMissingIndexRebuildsFromLedger", ledgerJournal.testCorruptOrMissingIndexRebuildsFromLedger),
    ("testLedgerReplacedWithSameSizeContents", ledgerJournal.testLedgerReplacedWithSameSizeContents),
    ("testLedgerDeletedWhileIndexHasEvents", ledgerJournal.testLedgerDeletedWhileIndexHasEvents),
    ("testDeleteExpiredBytePreservingAndDailyThrottle", ledgerJournal.testDeleteExpiredBytePreservingAndDailyThrottle),
    ("testDeleteExpiredRenameFailure", ledgerJournal.testDeleteExpiredRenameFailure),
    ("testUndecodableLineReservesId", ledgerJournal.testUndecodableLineReservesId),
    ("testTwoInstancesAlternatingAppends", ledgerJournal.testTwoInstancesAlternatingAppends),
    ("testRebuiltIndexEqualsIncrementalIndex", ledgerJournal.testRebuiltIndexEqualsIncrementalIndex),
    ("testCleaningUpNeverLeavesALedgerThatIsRefused", ledgerJournal.testCleaningUpNeverLeavesALedgerThatIsRefused),
    ("testMemoryStaysLowWhileTheIndexIsMade", ledgerJournal.testMemoryStaysLowWhileTheIndexIsMade),
    ("testIndexReplacedByAnotherProcess", ledgerJournal.testIndexReplacedByAnotherProcess),
    ("testLimitsLeftUnconfirmedByAnotherProcessAreConfirmed", ledgerJournal.testLimitsLeftUnconfirmedByAnotherProcessAreConfirmed),
    ("testReservedIdsGiveTheSameUsageAfterARebuild", ledgerJournal.testReservedIdsGiveTheSameUsageAfterARebuild),
    ("testReservedIdsGoWithTheirExpiredLines", ledgerJournal.testReservedIdsGoWithTheirExpiredLines),
    ("testReservedIdsStayIfTheLedgerIsNotCleaned", ledgerJournal.testReservedIdsStayIfTheLedgerIsNotCleaned),
    ("testCleanedIndexEqualsOneMadeAnew", ledgerJournal.testCleanedIndexEqualsOneMadeAnew),
    ("testLimitsAfterAFailedSaveComeBackWithTheNextReading", ledgerJournal.testLimitsAfterAFailedSaveComeBackWithTheNextReading),
    ("testExpiredUsageIsNotShownAfterARebuild", ledgerJournal.testExpiredUsageIsNotShownAfterARebuild),
    ("testIndexWithoutWritePermissionIsMadeAgain", ledgerJournal.testIndexWithoutWritePermissionIsMadeAgain),
])

let ledgerStorage = LedgerStorageTests()
runSuite("LedgerStorageTests", [
    ("testAPageShowsOneStateOfTheDatabase", ledgerStorage.testAPageShowsOneStateOfTheDatabase),
    ("testFieldsAndFractionalSecondsAreCutToWholeSecondsOnAppend", ledgerStorage.testFieldsAndFractionalSecondsAreCutToWholeSecondsOnAppend),
    ("testFailedAppendStoresNothingAndNamesStayRight", ledgerStorage.testFailedAppendStoresNothingAndNamesStayRight),
    ("testAppendWaitsForAnotherWriter", ledgerStorage.testAppendWaitsForAnotherWriter),
    ("testAnIdIsStoredOnceWithinABatchAndAcrossInstances", ledgerStorage.testAnIdIsStoredOnceWithinABatchAndAcrossInstances),
    ("testOrder", ledgerStorage.testOrder),
    ("testRetentionCutoffIsExact", ledgerStorage.testRetentionCutoffIsExact),
    ("testUnusedNamesAreRemovedAndNeverMixedUp", ledgerStorage.testUnusedNamesAreRemovedAndNeverMixedUp),
    ("testTextsWithNULAndEmptyTextsStayDistinct", ledgerStorage.testTextsWithNULAndEmptyTextsStayDistinct),
    ("testFailedWriteReopensTheDatabase", ledgerStorage.testFailedWriteReopensTheDatabase),
    ("testRevision", ledgerStorage.testRevision),
    ("testQueriesAndWritesInsideAWalk", ledgerStorage.testQueriesAndWritesInsideAWalk),
    ("testDatabaseFilesAreReadableByTheUserOnly", ledgerStorage.testDatabaseFilesAreReadableByTheUserOnly),
    ("testDatabaseOfANewerVersionIsRebuiltFromLedger", ledgerStorage.testDatabaseOfANewerVersionIsRebuiltFromLedger),
    ("testMarks", ledgerStorage.testMarks),
    ("testAggregationsMatchAPlainComputation", ledgerStorage.testAggregationsMatchAPlainComputation),
])

let refreshIntegrity = RefreshIntegrityTests()
runSuite("RefreshIntegrityTests", [
    ("testCrashBetweenEventsAndMarksCountsNothingTwice", refreshIntegrity.testCrashBetweenEventsAndMarksCountsNothingTwice),
    ("testFailedEventWriteKeepsMarks", refreshIntegrity.testFailedEventWriteKeepsMarks),
    ("testLimitsSaveFailureKeepsThatProvidersMarks", refreshIntegrity.testLimitsSaveFailureKeepsThatProvidersMarks),
    ("testChangedLogsGiveTheTotalsOfReadingThemFromScratch", refreshIntegrity.testChangedLogsGiveTheTotalsOfReadingThemFromScratch),
    ("testGrownAndTruncatedRunningTotals", refreshIntegrity.testGrownAndTruncatedRunningTotals),
    ("testMarksUnderTheOldSpellingOfALinkedFolder", refreshIntegrity.testMarksUnderTheOldSpellingOfALinkedFolder),
    ("testRefreshIsSkippedWhileTheIndexCannotBeMadeAndRecovers", refreshIntegrity.testRefreshIsSkippedWhileTheIndexCannotBeMadeAndRecovers),
    ("testStoredUsageIsShownWithoutWriteAccess", refreshIntegrity.testStoredUsageIsShownWithoutWriteAccess),
    ("testPendingJournalWithoutWriteAccessIsNotIgnored", refreshIntegrity.testPendingJournalWithoutWriteAccessIsNotIgnored),
    ("testDamageWhileRunningIsNoticedAndNothingIsLost", refreshIntegrity.testDamageWhileRunningIsNoticedAndNothingIsLost),
])

let slim = SlimTests()
runSuite("SlimTests", [
    ("testWatchPlanMapsPathsToProviders", slim.testWatchPlanMapsPathsToProviders),
    ("testRefreshOnlyReadsRequestedProvidersButCountsAll", slim.testRefreshOnlyReadsRequestedProvidersButCountsAll),
    ("testCheckerLoopFetchesOnEnableAndRepeats", slim.testCheckerLoopFetchesOnEnableAndRepeats),
    ("testCheckerLoopRunsOneFetchAtATimeAndDropsLateResults", slim.testCheckerLoopRunsOneFetchAtATimeAndDropsLateResults),
    ("testCheckerLoopAccountChangeDropsRunningResult", slim.testCheckerLoopAccountChangeDropsRunningResult),
    ("testCheckerLoopHonoursServerPause", slim.testCheckerLoopHonoursServerPause),
])

let malformedCount = MalformedCountTests()
runSuite("MalformedCountTests", [
    ("testClaudeSkipsLinesWithOutOfRangeCounts", malformedCount.testClaudeSkipsLinesWithOutOfRangeCounts),
    ("testAgySkipsLinesWithOutOfRangeCountsAndKeepsItsBaseline", malformedCount.testAgySkipsLinesWithOutOfRangeCountsAndKeepsItsBaseline),
    ("testGrokSkipsOutOfRangeTotalsAndKeepsItsBaseline", malformedCount.testGrokSkipsOutOfRangeTotalsAndKeepsItsBaseline),
    ("testCodexSkipsOutOfRangeTotalsAndKeepsItsBaseline", malformedCount.testCodexSkipsOutOfRangeTotalsAndKeepsItsBaseline),
    ("testRetentionOfZeroOrBelowKeepsRecentHistory", malformedCount.testRetentionOfZeroOrBelowKeepsRecentHistory),
    ("testAntigravitySummaryClampsAHandEditedPercent", malformedCount.testAntigravitySummaryClampsAHandEditedPercent),
])

let huntLimit = HuntLimitTests()
runSuite("HuntLimitTests", [
    ("testWeeklyOnlyWarningsAndEmptyData", huntLimit.testWeeklyOnlyWarningsAndEmptyData),
    ("testPrimaryWarningsStayUnchanged", huntLimit.testPrimaryWarningsStayUnchanged),
    ("testDecreaseReplayWithAndWithoutRestart", huntLimit.testDecreaseReplayWithAndWithoutRestart),
    ("testNewWindowReplayWithAndWithoutRestart", huntLimit.testNewWindowReplayWithAndWithoutRestart),
    ("testCandidatesRequireADifferentPersistedSecond", huntLimit.testCandidatesRequireADifferentPersistedSecond),
    ("testDSTRepeatedHoursStaySeparate", huntLimit.testDSTRepeatedHoursStaySeparate),
    ("testNormalHourlyBucketsAndEmptyInterval", huntLimit.testNormalHourlyBucketsAndEmptyInterval),
])

let huntRange = HuntRangeTests()
runSuite("HuntRangeTests", [
    ("testInvertedCustomRangeSwapsEndpointsBeforeDayRounding", huntRange.testInvertedCustomRangeSwapsEndpointsBeforeDayRounding),
    ("testEqualCustomRangeKeepsSingleDayBehavior", huntRange.testEqualCustomRangeKeepsSingleDayBehavior),
    ("testInvertedCustomRangeStillClampsEndToNow", huntRange.testInvertedCustomRangeStillClampsEndToNow),
    ("testCursorRecoveryInstructionRendersPlainTextWithoutRunBacktick", huntRange.testCursorRecoveryInstructionRendersPlainTextWithoutRunBacktick),
])

let huntReader = HuntReaderTests()
runSuite("HuntReaderTests", [
    ("testAgyCacheReadIsPerRequest", huntReader.testAgyCacheReadIsPerRequest),
    ("testSameSizeReplacementIsRead", huntReader.testSameSizeReplacementIsRead),
    ("testLargerReplacementIsReadFromZeroWithAFreshBaseline", huntReader.testLargerReplacementIsReadFromZeroWithAFreshBaseline),
    ("testAppendReadsOnlyTheNewLine", huntReader.testAppendReadsOnlyTheNewLine),
    ("testSavedStateWithoutIdentityIsNotReread", huntReader.testSavedStateWithoutIdentityIsNotReread),
])

finishTestRun()
