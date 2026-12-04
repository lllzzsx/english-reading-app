import 'models.dart';

/// 离线词族（衍生词）推导与例句目标词高亮（0.9.4）。
///
/// 解决原版离线词典 der 字段仅 ~10% 覆盖导致 able 看不到 ability、
/// act 看不到 action 等痛点：
/// 1. 内置高频不规则/音变词族表（所有候选词必须命中当前已加载词典才展示，
///    保证每个衍生词胶囊点进去都能直接跳转到真实词条）；
/// 2. 双向构词法规则（前缀/后缀剥离与派生 + 常见拼写交替 e 脱落 / y↔i /
///    ble↔bility / t↔ce / te↔tion），在词典内实时推导同族词；
/// 3. 例句高亮拆分：自动匹配目标词及其词形变化（复数/时态/分词/比较级），
///    方便在查词详情页对例句中的对应词做陶土色高亮标注。

/// 高频不规则或构词音变词族（每组内互为衍生词，仅返回实际收录于词典的词）。
const List<List<String>> _curatedFamilies = [
  ['able', 'ability', 'inability', 'unable', 'enable', 'disable', 'ably', 'capable', 'capability', 'incapable'],
  ['act', 'action', 'active', 'activity', 'actor', 'actress', 'actual', 'actually', 'react', 'reaction', 'interact', 'interaction', 'activate'],
  ['decide', 'decision', 'decisive', 'indecisive'],
  ['explain', 'explanation', 'explanatory'],
  ['describe', 'description', 'descriptive'],
  ['receive', 'reception', 'receptive', 'receipt', 'receiver'],
  ['perceive', 'perception', 'perceptive'],
  ['conceive', 'conception', 'concept', 'conceptual'],
  ['deceive', 'deception', 'deceptive'],
  ['consume', 'consumption', 'consumer'],
  ['assume', 'assumption'],
  ['presume', 'presumption'],
  ['resume', 'resumption'],
  ['produce', 'production', 'productive', 'product', 'producer', 'reproduce', 'reproduction'],
  ['reduce', 'reduction'],
  ['introduce', 'introduction', 'introductory'],
  ['induce', 'induction'],
  ['destroy', 'destruction', 'destructive'],
  ['construct', 'construction', 'constructive', 'structure', 'structural'],
  ['instruct', 'instruction', 'instructor', 'instructive'],
  ['succeed', 'success', 'successful', 'successfully', 'successive', 'successor'],
  ['proceed', 'procedure', 'process', 'procession'],
  ['exceed', 'excess', 'excessive'],
  ['conclude', 'conclusion', 'conclusive'],
  ['include', 'inclusion', 'inclusive'],
  ['exclude', 'exclusion', 'exclusive'],
  ['deep', 'depth', 'deepen', 'deeply'],
  ['high', 'height', 'heighten', 'highly'],
  ['wide', 'width', 'widen', 'widely'],
  ['long', 'length', 'lengthen', 'lengthy'],
  ['strong', 'strength', 'strengthen', 'strongly'],
  ['broad', 'breadth', 'broaden', 'broadly'],
  ['true', 'truth', 'truthful', 'truly'],
  ['young', 'youth', 'youthful'],
  ['grow', 'growth'],
  ['know', 'knowledge', 'knowledgeable', 'unknown', 'acknowledge'],
  ['choose', 'choice'],
  ['lose', 'loss', 'lost'],
  ['prove', 'proof', 'approve', 'approval', 'disapprove'],
  ['believe', 'belief', 'believable', 'unbelievable', 'disbelief'],
  ['relieve', 'relief'],
  ['grieve', 'grief'],
  ['die', 'death', 'dead', 'deadly', 'dying'],
  ['live', 'life', 'alive', 'lively', 'living', 'livelihood'],
  ['speak', 'speech', 'speaker', 'spoken', 'outspoken'],
  ['see', 'sight', 'vision', 'visual', 'visible', 'invisible', 'visibility'],
  ['vary', 'variety', 'various', 'variable', 'variation', 'invariable'],
  ['simple', 'simplify', 'simplicity', 'simply'],
  ['possible', 'possibility', 'impossible', 'possibly'],
  ['probable', 'probability', 'improbable', 'probably'],
  ['responsible', 'responsibility', 'irresponsible'],
  ['available', 'availability', 'unavailable'],
  ['stable', 'stability', 'stabilize', 'unstable', 'instability'],
  ['flexible', 'flexibility', 'inflexible'],
  ['clear', 'clarity', 'clarify', 'clearly', 'unclear'],
  ['pure', 'purity', 'purify', 'purely', 'impure'],
  ['curious', 'curiosity', 'curiously'],
  ['generous', 'generosity', 'generously'],
  ['anxious', 'anxiety', 'anxiously'],
  ['obey', 'obedience', 'obedient', 'disobey'],
  ['apply', 'application', 'applicant', 'applicable'],
  ['comply', 'compliance'],
  ['rely', 'reliable', 'reliability', 'reliance', 'unreliable'],
  ['deny', 'denial'],
  ['defy', 'defiance', 'defiant'],
  ['occupy', 'occupation', 'occupational', 'occupant'],
  ['satisfy', 'satisfaction', 'satisfactory', 'dissatisfy', 'unsatisfactory'],
  ['identify', 'identity', 'identification', 'identical'],
  ['qualify', 'qualification', 'qualified', 'disqualify'],
  ['modify', 'modification'],
  ['justify', 'justification', 'justified'],
  ['verify', 'verification'],
  ['specify', 'specific', 'specifically', 'specification'],
  ['classify', 'classification', 'class', 'classic', 'classical'],
  ['signify', 'significance', 'significant', 'significantly', 'insignificant'],
  ['economy', 'economic', 'economical', 'economist', 'economize'],
  ['science', 'scientific', 'scientist'],
  ['history', 'historical', 'historic', 'historian'],
  ['politics', 'political', 'politician', 'policy'],
  ['nation', 'national', 'nationality', 'international', 'nationwide'],
  ['nature', 'natural', 'naturally', 'unnatural'],
  ['culture', 'cultural', 'culturally'],
  ['tradition', 'traditional', 'traditionally'],
  ['emotion', 'emotional', 'emotionally'],
  ['person', 'personal', 'personality', 'personally', 'personnel'],
  ['origin', 'original', 'originally', 'originate'],
  ['industry', 'industrial', 'industrialize', 'industrious'],
  ['memory', 'memorize', 'memorial', 'memorable'],
  ['harmony', 'harmonious'],
  ['mystery', 'mysterious'],
  ['courage', 'courageous', 'encourage', 'encouragement', 'discourage'],
  ['danger', 'dangerous', 'endanger'],
  ['value', 'valuable', 'invaluable', 'evaluate', 'evaluation', 'devalue'],
  ['argue', 'argument', 'argumentative'],
  ['judge', 'judgment', 'judgement', 'judicial', 'prejudice'],
  ['govern', 'government', 'governmental', 'governor'],
  ['develop', 'development', 'developer', 'developing', 'developed'],
  ['achieve', 'achievement'],
  ['employ', 'employment', 'employer', 'employee', 'unemployed', 'unemployment'],
  ['manage', 'management', 'manager', 'manageable'],
  ['improve', 'improvement'],
  ['require', 'requirement'],
  ['acquire', 'acquisition'],
  ['inquire', 'inquiry', 'enquire', 'enquiry'],
  ['prefer', 'preference', 'preferable'],
  ['refer', 'reference'],
  ['differ', 'difference', 'different', 'differently', 'differentiate'],
  ['occur', 'occurrence'],
  ['exist', 'existence', 'existent', 'nonexistent', 'coexist'],
  ['insist', 'insistence', 'insistent'],
  ['persist', 'persistence', 'persistent'],
  ['resist', 'resistance', 'resistant'],
  ['assist', 'assistance', 'assistant'],
  ['depend', 'dependence', 'dependent', 'independent', 'independence', 'dependable'],
  ['attend', 'attendance', 'attention', 'attentive', 'attendant'],
  ['intend', 'intention', 'intentional', 'unintentional'],
  ['extend', 'extension', 'extensive'],
  ['expand', 'expansion', 'expansive'],
  ['respond', 'response', 'responsive', 'respondent'],
  ['defend', 'defense', 'defence', 'defensive', 'defender'],
  ['offend', 'offense', 'offence', 'offensive', 'offender'],
  ['permit', 'permission', 'permissive'],
  ['admit', 'admission', 'admittedly'],
  ['submit', 'submission'],
  ['commit', 'commitment', 'commission', 'committee'],
  ['emit', 'emission'],
  ['omit', 'omission'],
  ['transmit', 'transmission'],
  ['attract', 'attraction', 'attractive', 'unattractive'],
  ['create', 'creation', 'creative', 'creativity', 'creator', 'creature'],
  ['educate', 'education', 'educational', 'educator'],
  ['communicate', 'communication', 'communicative'],
  ['operate', 'operation', 'operational', 'operator', 'cooperate', 'cooperation', 'cooperative'],
  ['organize', 'organization', 'organizational', 'organizer'],
  ['realize', 'realization', 'real', 'reality', 'realistic', 'really'],
  ['recognize', 'recognition', 'recognizable'],
  ['analyze', 'analysis', 'analyst', 'analytical'],
  ['emphasize', 'emphasis', 'emphatic'],
  ['criticize', 'critic', 'critical', 'criticism'],
  ['sympathize', 'sympathy', 'sympathetic'],
  ['apologize', 'apology'],
  ['form', 'formal', 'informal', 'formation', 'format', 'transform', 'transformation', 'reform', 'perform', 'performance', 'inform', 'information', 'uniform'],
  ['press', 'pressure', 'express', 'expression', 'expressive', 'impress', 'impression', 'impressive', 'depress', 'depression', 'suppress', 'compress'],
  ['pose', 'position', 'compose', 'composition', 'expose', 'exposure', 'oppose', 'opposition', 'opposite', 'propose', 'proposal', 'suppose', 'dispose', 'disposal', 'impose'],
  ['serve', 'service', 'servant', 'preserve', 'preservation', 'conserve', 'conservation', 'observe', 'observation', 'deserve', 'reserve', 'reservation'],
  ['sense', 'sensitive', 'sensitivity', 'sensible', 'sensation', 'nonsense', 'consensus'],
  ['solve', 'solution', 'resolve', 'resolution', 'dissolve', 'absolve'],
  ['evolve', 'evolution', 'evolutionary'],
  ['involve', 'involvement'],
  ['compete', 'competition', 'competitive', 'competitor'],
  ['repeat', 'repetition', 'repetitive'],
  ['compare', 'comparison', 'comparative', 'comparable'],
  ['prepare', 'preparation', 'preparatory'],
  ['declare', 'declaration'],
  ['separate', 'separation', 'separately'],
  ['celebrate', 'celebration'],
  ['generate', 'generation', 'generator'],
  ['integrate', 'integration', 'integrity'],
  ['migrate', 'migration', 'migrant', 'immigrate', 'immigration', 'emigrate'],
  ['relate', 'relation', 'relationship', 'relative', 'relatively', 'correlate'],
  ['translate', 'translation', 'translator'],
  ['hesitate', 'hesitation'],
  ['imitate', 'imitation'],
  ['irritate', 'irritation'],
  ['motivate', 'motivation', 'motive'],
  ['regulate', 'regulation', 'regulatory', 'regular', 'regularly', 'irregular'],
  ['stimulate', 'stimulation', 'stimulus'],
  ['circulate', 'circulation', 'circle', 'circular'],
  ['calculate', 'calculation', 'calculator'],
  ['accumulate', 'accumulation'],
  ['speculate', 'speculation', 'speculative'],
  ['negotiate', 'negotiation'],
  ['appreciate', 'appreciation', 'appreciative'],
  ['associate', 'association'],
  ['initiate', 'initiative', 'initial', 'initially'],
  ['investigate', 'investigation', 'investigator'],
  ['participate', 'participation', 'participant'],
  ['anticipate', 'anticipation'],
  ['concentrate', 'concentration'],
  ['demonstrate', 'demonstration'],
  ['illustrate', 'illustration'],
  ['frustrate', 'frustration'],
  ['penetrate', 'penetration'],
  ['administer', 'administration', 'administrative', 'administrator'],
  ['register', 'registration'],
  ['consider', 'consideration', 'considerable', 'considerate'],
  ['discover', 'discovery'],
  ['recover', 'recovery'],
  ['deliver', 'delivery'],
  ['enter', 'entrance', 'entry'],
  ['center', 'centre', 'central', 'centralize', 'concentrate'],
  ['differ', 'difference', 'different', 'indifferent'],
  ['equal', 'equality', 'equally', 'unequal', 'inequality', 'equivalent'],
  ['legal', 'legally', 'illegal', 'legislation', 'legitimate'],
  ['moral', 'morality', 'immoral', 'morally'],
  ['normal', 'normally', 'abnormal'],
  ['social', 'society', 'socialist', 'socialize', 'associate'],
  ['special', 'specialize', 'specialist', 'specialty', 'especially'],
  ['official', 'officially', 'unofficial', 'office', 'officer'],
  ['finance', 'financial', 'financially'],
  ['commerce', 'commercial'],
  ['benefit', 'beneficial', 'beneficiary'],
  ['effect', 'effective', 'effectively', 'ineffective', 'efficiency', 'efficient'],
  ['affect', 'affection', 'affectionate'],
  ['infect', 'infection', 'infectious'],
  ['reflect', 'reflection', 'reflective'],
  ['protect', 'protection', 'protective'],
  ['detect', 'detection', 'detective', 'detector'],
  ['direct', 'direction', 'director', 'directly', 'indirect', 'directory'],
  ['correct', 'correction', 'correctly', 'incorrect'],
  ['collect', 'collection', 'collective'],
  ['select', 'selection', 'selective'],
  ['elect', 'election', 'electoral'],
  ['connect', 'connection', 'disconnect', 'interconnect'],
  ['inspect', 'inspection', 'inspector'],
  ['respect', 'respectful', 'respective', 'respectively', 'disrespect'],
  ['expect', 'expectation', 'unexpected', 'unexpectedly'],
  ['suspect', 'suspicion', 'suspicious'],
  ['accept', 'acceptance', 'acceptable', 'unacceptable'],
  ['except', 'exception', 'exceptional'],
  ['adapt', 'adaptation', 'adaptable'],
  ['adopt', 'adoption'],
  ['interrupt', 'interruption'],
  ['corrupt', 'corruption'],
  ['erupt', 'eruption'],
  ['bankrupt', 'bankruptcy'],
  ['predict', 'prediction', 'predictable', 'unpredictable'],
  ['contradict', 'contradiction', 'contradictory'],
  ['addict', 'addiction', 'addictive'],
  ['restrict', 'restriction', 'restrictive'],
  ['strict', 'strictly', 'strictness'],
  ['distinct', 'distinction', 'distinctive', 'distinguish'],
  ['extinct', 'extinction'],
  ['instinct', 'instinctive'],
  ['continue', 'continuous', 'continual', 'continuity', 'discontinue'],
  ['contribute', 'contribution', 'contributor'],
  ['distribute', 'distribution'],
  ['attribute', 'attribution'],
  ['substitute', 'substitution'],
  ['constitute', 'constitution', 'constitutional'],
  ['institute', 'institution', 'institutional'],
  ['pollute', 'pollution', 'pollutant'],
  ['execute', 'execution', 'executive'],
  ['prosecute', 'prosecution'],
  ['persecute', 'persecution'],
  ['pursue', 'pursuit'],
  ['argue', 'argument'],
  ['rescue', 'rescuer'],
  ['continue', 'continuation'],
  ['vary', 'variant', 'variance'],
  ['marry', 'marriage', 'married', 'unmarried'],
  ['carry', 'carriage', 'carrier'],
  ['bury', 'burial'],
  ['try', 'trial'],
  ['fly', 'flight'],
  ['weigh', 'weight', 'overweight', 'outweigh'],
  ['laugh', 'laughter'],
  ['please', 'pleasure', 'pleasant', 'unpleasant', 'displease'],
  ['measure', 'measurement', 'measurable'],
  ['expose', 'exposition'],
  ['close', 'closure', 'disclose', 'disclosure', 'enclose'],
  ['fail', 'failure'],
  ['depart', 'departure'],
  ['sign', 'signature', 'signal', 'significant', 'design', 'assign', 'assignment', 'resign', 'resignation'],
  ['combine', 'combination'],
  ['define', 'definition', 'definite', 'definitely', 'indefinite'],
  ['determine', 'determination', 'determined'],
  ['examine', 'examination'],
  ['imagine', 'imagination', 'imaginative', 'imaginary'],
  ['decline', 'declination'],
  ['incline', 'inclination'],
  ['explain', 'explanation'],
  ['complain', 'complaint'],
  ['contain', 'container', 'content'],
  ['maintain', 'maintenance'],
  ['sustain', 'sustainable', 'sustainability'],
  ['retain', 'retention'],
  ['obtain', 'obtainable'],
  ['entertain', 'entertainment', 'entertaining'],
  ['remain', 'remainder', 'remaining'],
  ['certain', 'certainty', 'certainly', 'uncertain', 'uncertainty'],
  ['curtain', 'curtains'],
  ['appear', 'appearance', 'disappear', 'disappearance', 'apparent', 'apparently'],
  ['compare', 'comparable'],
  ['aware', 'awareness', 'unaware'],
  ['care', 'careful', 'carefully', 'careless', 'carelessness'],
  ['share', 'shareholder'],
  ['spare', 'sparingly'],
  ['rare', 'rarely', 'rarity'],
  ['bare', 'barely'],
  ['fair', 'fairly', 'fairness', 'unfair'],
  ['pair', 'impair', 'repair'],
  ['heal', 'health', 'healthy', 'unhealthy'],
  ['wealth', 'wealthy'],
  ['steal', 'stealth'],
  ['breathe', 'breath', 'breathless'],
  ['bathe', 'bath'],
  ['clothe', 'cloth', 'clothing', 'clothes'],
  ['succeed', 'success'],
  ['feed', 'food'],
  ['bleed', 'blood', 'bloody'],
  ['lead', 'leader', 'leadership', 'leading', 'mislead'],
  ['read', 'reader', 'reading', 'readable'],
  ['write', 'writer', 'writing', 'written', 'rewrite'],
  ['think', 'thought', 'thoughtful', 'thoughtless', 'thinker'],
  ['teach', 'teacher', 'teaching'],
  ['learn', 'learner', 'learning', 'learned'],
  ['know', 'known', 'unknown'],
  ['understand', 'understanding', 'misunderstand', 'understandable'],
  ['stand', 'standard', 'standardize', 'outstanding', 'withstand'],
  ['exist', 'existing'],
  ['resist', 'irresistible'],
  ['access', 'accessible', 'inaccessible', 'accessibility'],
  ['process', 'processor', 'processing'],
  ['progress', 'progressive'],
  ['express', 'expression'],
  ['possess', 'possession'],
  ['obsess', 'obsession', 'obsessive'],
  ['assess', 'assessment'],
  ['stress', 'stressful'],
  ['press', 'pressing'],
  ['use', 'useful', 'useless', 'usage', 'user', 'usual', 'usually', 'unusual', 'abuse', 'misuse', 'reuse'],
  ['accuse', 'accusation'],
  ['excuse', 'excusable'],
  ['refuse', 'refusal'],
  ['confuse', 'confusion', 'confusing'],
  ['amuse', 'amusement', 'amusing'],
  ['diffuse', 'diffusion'],
  ['enthusiasm', 'enthusiastic'],
  ['optimism', 'optimist', 'optimistic'],
  ['pessimism', 'pessimist', 'pessimistic'],
  ['criticism', 'critical'],
  ['mechanism', 'mechanical', 'mechanic'],
  ['journalism', 'journalist', 'journal'],
  ['tourism', 'tourist', 'tour'],
  ['symbol', 'symbolic', 'symbolize'],
  ['system', 'systematic', 'systematically'],
  ['problem', 'problematic'],
  ['drama', 'dramatic', 'dramatically'],
  ['climate', 'climatic'],
  ['democracy', 'democratic', 'democrat'],
  ['bureaucracy', 'bureaucratic'],
  ['diplomacy', 'diplomatic', 'diplomat'],
  ['privacy', 'private', 'privately'],
  ['accuracy', 'accurate', 'accurately', 'inaccurate'],
  ['adequacy', 'adequate', 'adequately', 'inadequate'],
  ['literacy', 'literate', 'illiterate', 'literature', 'literary'],
  ['efficiency', 'efficient', 'efficiently', 'inefficient'],
  ['sufficiency', 'sufficient', 'sufficiently', 'insufficient'],
  ['frequency', 'frequent', 'frequently', 'infrequent'],
  ['urgency', 'urgent', 'urgently'],
  ['agency', 'agent'],
  ['emergency', 'emerge', 'emergence', 'emerging'],
  ['currency', 'current', 'currently'],
  ['fluency', 'fluent', 'fluently'],
  ['tendency', 'tend'],
  ['consistency', 'consistent', 'consistently', 'inconsistent'],
  ['transparency', 'transparent'],
  ['deficiency', 'deficient'],
  ['proficiency', 'proficient'],
  ['dominate', 'dominant', 'dominance', 'domination'],
  ['tolerate', 'tolerant', 'tolerance', 'intolerant'],
  ['ignore', 'ignorant', 'ignorance'],
  ['arrogant', 'arrogance'],
  ['elegant', 'elegance'],
  ['relevant', 'relevance', 'irrelevant'],
  ['abundant', 'abundance'],
  ['distant', 'distance'],
  ['instant', 'instance', 'instantly'],
  ['constant', 'constantly', 'constancy'],
  ['important', 'importance', 'unimportant'],
  ['significant', 'significance'],
  ['brilliant', 'brilliance'],
  ['reliant', 'reliance'],
  ['pregnant', 'pregnancy'],
  ['vacant', 'vacancy'],
  ['evident', 'evidence', 'evidently'],
  ['confident', 'confidence', 'confidently', 'confidential'],
  ['convenient', 'convenience', 'inconvenient', 'inconvenience'],
  ['patient', 'patience', 'impatient'],
  ['silent', 'silence', 'silently'],
  ['violent', 'violence', 'violently'],
  ['absent', 'absence'],
  ['present', 'presence', 'presentation', 'represent', 'representative', 'representation'],
  ['intelligent', 'intelligence'],
  ['diligent', 'diligence'],
  ['negligent', 'negligence', 'neglect'],
  ['innocent', 'innocence'],
  ['magnificent', 'magnificence'],
  ['permanent', 'permanence', 'permanently'],
  ['prominent', 'prominence'],
  ['competent', 'competence', 'incompetent'],
  ['coherent', 'coherence'],
  ['inherent', 'inherently'],
  ['adolescent', 'adolescence'],
  ['consequent', 'consequence', 'consequently'],
  ['subsequent', 'subsequently'],
  ['eloquent', 'eloquence'],
  ['ambition', 'ambitious'],
  ['caution', 'cautious', 'precaution'],
  ['nutrition', 'nutritious', 'nutrient'],
  ['superstition', 'superstitious'],
  ['religion', 'religious'],
  ['region', 'regional'],
  ['contagion', 'contagious'],
  ['curiosity', 'curious'],
  ['envy', 'envious'],
  ['fury', 'furious'],
  ['luxury', 'luxurious'],
  ['glory', 'glorious'],
  ['victory', 'victorious'],
  ['harmony', 'harmonious'],
  ['industry', 'industrious'],
  ['space', 'spacious', 'spatial'],
  ['grace', 'graceful', 'gracious'],
  ['ambiguous', 'ambiguity'],
  ['anonymous', 'anonymity'],
  ['continuous', 'continuity'],
  ['diverse', 'diversity', 'diversify'],
  ['adverse', 'adversity'],
  ['reverse', 'reversal', 'irreversible'],
  ['universe', 'universal', 'universally', 'university'],
  ['intense', 'intensity', 'intensify', 'intensive'],
  ['dense', 'density'],
  ['immense', 'immensely'],
  ['secure', 'security', 'insecure', 'insecurity'],
  ['mature', 'maturity', 'immature'],
  ['obscure', 'obscurity'],
  ['major', 'majority'],
  ['minor', 'minority'],
  ['prior', 'priority'],
  ['superior', 'superiority'],
  ['inferior', 'inferiority'],
  ['senior', 'seniority'],
  ['popular', 'popularity', 'popularize', 'unpopular'],
  ['similar', 'similarity', 'similarly', 'dissimilar'],
  ['familiar', 'familiarity', 'unfamiliar'],
  ['peculiar', 'peculiarity'],
  ['regular', 'regularity'],
  ['singular', 'singularity'],
  ['particular', 'particularly'],
  ['active', 'activity'],
  ['creative', 'creativity'],
  ['productive', 'productivity'],
  ['objective', 'objectivity', 'object', 'objection'],
  ['subjective', 'subjectivity', 'subject'],
  ['sensitive', 'sensitivity'],
  ['relative', 'relativity'],
  ['positive', 'positively'],
  ['negative', 'negatively'],
  ['native', 'nation'],
  ['complex', 'complexity'],
  ['public', 'publicity', 'publicly', 'publish', 'publication', 'publisher', 'republic'],
  ['electric', 'electricity', 'electronic', 'electronics'],
  ['authentic', 'authenticity'],
  ['domestic', 'domesticate'],
  ['elastic', 'elasticity'],
  ['ethnic', 'ethnicity'],
  ['plastic', 'plasticity'],
  ['toxic', 'toxicity'],
  ['valid', 'validity', 'validate', 'invalid'],
  ['solid', 'solidarity', 'solidify'],
  ['rapid', 'rapidity', 'rapidly'],
  ['rigid', 'rigidity'],
  ['humid', 'humidity'],
  ['stupid', 'stupidity'],
  ['acid', 'acidity'],
  ['liquid', 'liquidity'],
  ['mobile', 'mobility', 'mobilize', 'automobile'],
  ['fertile', 'fertility', 'fertilize', 'fertilizer'],
  ['hostile', 'hostility'],
  ['fragile', 'fragility'],
  ['agile', 'agility'],
  ['versatile', 'versatility'],
  ['vulnerable', 'vulnerability'],
  ['sustainable', 'sustainability'],
  ['reliable', 'reliability'],
  ['profitable', 'profitability', 'profit'],
  ['compatible', 'compatibility', 'incompatible'],
  ['credible', 'credibility', 'incredible', 'credit'],
  ['legible', 'legibility', 'illegible'],
  ['tangible', 'intangible'],
  ['eligible', 'eligibility'],
  ['feasible', 'feasibility'],
  ['plausible', 'plausibility'],
  ['account', 'accountable', 'accountability', 'accountant', 'accounting'],
  ['afford', 'affordable'],
  ['avoid', 'avoidable', 'unavoidable', 'avoidance'],
  ['bear', 'bearable', 'unbearable'],
  ['comfort', 'comfortable', 'uncomfortable', 'discomfort'],
  ['desire', 'desirable', 'undesirable'],
  ['enjoy', 'enjoyable', 'enjoyment'],
  ['favor', 'favour', 'favorable', 'favourable', 'favorite', 'favourite'],
  ['honor', 'honour', 'honorable', 'honourable'],
  ['predict', 'predictable'],
  ['reason', 'reasonable', 'unreasonable', 'reasoning'],
  ['remark', 'remarkable', 'remarkably'],
  ['suit', 'suitable', 'unsuitable'],
  ['value', 'valuable'],
  ['vary', 'variable'],
  ['fashion', 'fashionable'],
  ['memory', 'memorable'],
  ['notice', 'noticeable'],
  ['peace', 'peaceful', 'peacefully'],
  ['power', 'powerful', 'powerless', 'empower'],
  ['hope', 'hopeful', 'hopefully', 'hopeless'],
  ['help', 'helpful', 'helpless'],
  ['harm', 'harmful', 'harmless'],
  ['pain', 'painful', 'painless'],
  ['skill', 'skillful', 'skilful', 'skilled', 'unskilled'],
  ['success', 'successful'],
  ['stress', 'stressful'],
  ['wonder', 'wonderful', 'wonderfully'],
  ['doubt', 'doubtful', 'undoubtedly'],
  ['faith', 'faithful', 'unfaithful'],
  ['fear', 'fearful', 'fearless'],
  ['meaning', 'mean', 'meaningful', 'meaningless'],
  ['law', 'lawful', 'unlawful', 'lawyer', 'lawsuit'],
  ['mind', 'mindful', 'mindless', 'remind', 'reminder'],
  ['mercy', 'merciful', 'merciless'],
  ['beauty', 'beautiful', 'beautifully', 'beautify'],
  ['duty', 'dutiful'],
  ['plenty', 'plentiful'],
  ['pity', 'pitiful'],
  ['wealth', 'wealthy'],
  ['health', 'healthy'],
  ['worth', 'worthy', 'worthless', 'worthwhile'],
  ['guilt', 'guilty'],
  ['fault', 'faulty'],
  ['risk', 'risky'],
  ['luck', 'lucky', 'luckily', 'unlucky'],
  ['noise', 'noisy'],
  ['anger', 'angry', 'angrily'],
  ['hunger', 'hungry'],
  ['thirst', 'thirsty'],
  ['sleep', 'sleepy', 'asleep', 'sleepless'],
  ['ease', 'easy', 'easily', 'uneasy', 'disease'],
  ['greed', 'greedy'],
  ['need', 'needy', 'needless'],
  ['speed', 'speedy'],
  ['cloud', 'cloudy'],
  ['sun', 'sunny'],
  ['wind', 'windy'],
  ['rain', 'rainy'],
  ['storm', 'stormy'],
  ['fog', 'foggy'],
  ['mud', 'muddy'],
  ['dust', 'dusty'],
  ['dirt', 'dirty'],
  ['salt', 'salty'],
  ['taste', 'tasty', 'tasteless'],
  ['juice', 'juicy'],
  ['ice', 'icy'],
  ['shade', 'shady'],
  ['shine', 'shiny'],
  ['smoke', 'smoky'],
  ['wood', 'wooden'],
  ['gold', 'golden'],
  ['wool', 'woolen', 'woollen'],
  ['silk', 'silky'],
  ['threat', 'threaten', 'threatening'],
  ['fright', 'frighten', 'frightening', 'frightened'],
  ['bright', 'brighten', 'brightly', 'brightness'],
  ['tight', 'tighten', 'tightly'],
  ['light', 'lighten', 'lightly', 'enlighten', 'enlightenment', 'highlight'],
  ['soft', 'soften', 'softly'],
  ['hard', 'harden', 'hardly', 'hardship'],
  ['sharp', 'sharpen', 'sharply'],
  ['short', 'shorten', 'shortly', 'shortage', 'shortcoming'],
  ['weak', 'weaken', 'weakness'],
  ['dark', 'darken', 'darkness'],
  ['thick', 'thicken', 'thickness'],
  ['sweet', 'sweeten', 'sweetness'],
  ['ripe', 'ripen'],
  ['loose', 'loosen', 'loosely'],
  ['worse', 'worsen', 'worst', 'bad', 'badly'],
  ['less', 'lessen', 'lesser'],
  ['fast', 'fasten'],
  ['flat', 'flatten'],
  ['sad', 'sadden', 'sadly', 'sadness'],
  ['mad', 'madden', 'madness'],
  ['glad', 'gladden', 'gladly'],
  ['red', 'redden'],
  ['white', 'whiten'],
  ['black', 'blacken'],
  ['fresh', 'freshen', 'refresh', 'refreshing'],
  ['awake', 'awaken', 'wake'],
  ['forbid', 'forbidden'],
  ['forgive', 'forgiveness'],
  ['forget', 'forgetful', 'unforgettable'],
  ['give', 'gift', 'gifted'],
  ['drive', 'driver'],
  ['ride', 'rider'],
  ['strike', 'striking'],
  ['break', 'broken', 'breakthrough', 'breakdown', 'outbreak'],
  ['freeze', 'frozen', 'freezing'],
  ['steal', 'stolen'],
  ['hide', 'hidden'],
  ['bite', 'bitter', 'bitterness'],
  ['rise', 'arise', 'raise'],
  ['fall', 'fallen'],
  ['know', 'knowledge'],
  ['grow', 'growing', 'grown'],
  ['throw', 'overthrow'],
  ['draw', 'drawing', 'withdraw', 'withdrawal', 'drawback'],
  ['blow', 'blown'],
  ['flow', 'overflow', 'fluent'],
  ['hold', 'holder', 'uphold', 'withhold', 'household', 'threshold'],
  ['stand', 'understand', 'withstanding'],
  ['take', 'undertake', 'overtake', 'mistake', 'mistaken', 'intake', 'outtake'],
  ['make', 'maker', 'making', 'remake'],
  ['come', 'outcome', 'income', 'overcome', 'become', 'welcome'],
  ['go', 'undergo', 'ongoing', 'outgoing'],
  ['set', 'upset', 'offset', 'onset', 'outset', 'reset', 'setting'],
  ['put', 'input', 'output'],
  ['turn', 'return', 'overturn', 'turnover', 'upturn', 'downturn'],
  ['look', 'outlook', 'overlook', 'lookout'],
  ['break', 'unbreakable'],
  ['build', 'building', 'builder', 'rebuild'],
  ['spend', 'spending', 'expense', 'expensive', 'inexpensive', 'expenditure'],
  ['lend', 'loan'],
  ['send', 'sender', 'mission'],
  ['bend', 'flexible'],
  ['tend', 'tendency', 'trend'],
  ['bind', 'bound', 'boundary', 'bundle'],
  ['find', 'finding', 'founder'],
  ['found', 'foundation', 'founder'],
  ['wind', 'unwind'],
  ['grind', 'ground'],
];

Map<String, Set<String>>? _curatedIndex;

Map<String, Set<String>> _getCuratedIndex() {
  if (_curatedIndex != null) return _curatedIndex!;
  final idx = <String, Set<String>>{};
  for (final group in _curatedFamilies) {
    for (final w in group) {
      final bucket = idx.putIfAbsent(w, () => <String>{});
      for (final other in group) {
        if (other != w) bucket.add(other);
      }
    }
  }
  _curatedIndex = idx;
  return idx;
}

const List<String> _prefixes = [
  'inter', 'under', 'over', 'anti', 'non', 'dis', 'mis', 'pre', 'sub', 'out',
  'un', 'in', 'im', 'il', 'ir', 're', 'en', 'em',
];

const List<String> _suffixes = [
  'ability', 'ibility', 'ization', 'isation', 'ational', 'iveness',
  'fulness', 'less', 'ment', 'ness', 'tion', 'sion', 'ance', 'ence',
  'ancy', 'ency', 'ship', 'hood', 'able', 'ible', 'ical', 'ious',
  'eous', 'ative', 'itive', 'ally', 'ize', 'ise', 'ify', 'ate',
  'ity', 'ism', 'ist', 'ive', 'ous', 'ful', 'ish', 'ary', 'ory',
  'al', 'ic', 'er', 'or', 'ee', 'en', 'ly', 'ty', 'y',
];

/// 为给定词条推导离线同族衍生词（与词典原有 der 合并去重，全部保证在 dict 内存在）。
List<String> resolveDerivatives(
  DictEntry entry,
  Map<String, DictEntry> dict, {
  int maxCount = 14,
}) {
  final word = entry.word.toLowerCase();
  final inflections = entry.forms.values.map((v) => v.toLowerCase()).toSet();
  final found = <String>{};

  void tryAdd(String cand) {
    if (cand == word || cand.length < 3) return;
    if (inflections.contains(cand)) return;
    if (dict.containsKey(cand)) found.add(cand);
  }

  // 1. 词典自带衍生词优先保留
  for (final d in entry.derivatives) {
    tryAdd(d.toLowerCase());
  }

  // 2. 高频音变/不规则词族表（如 able ↔ ability / unable / enable / disable）
  final curated = _getCuratedIndex()[word];
  if (curated != null) {
    for (final c in curated) {
      tryAdd(c);
    }
  }

  // 3. 构词法双向推导：先提取可能的词干，再从词干往外派生，全部用 dict 过滤防误伤
  final stems = _extractStems(word, dict);
  for (final stem in stems) {
    tryAdd(stem);
    for (final cand in _expandFromStem(stem)) {
      tryAdd(cand);
    }
  }
  for (final cand in _expandFromStem(word)) {
    tryAdd(cand);
  }

  // 排序：词典自带 + 词族表命中靠前，其余按长度与字母序稳定排列
  final priority = <String>{
    ...entry.derivatives.map((e) => e.toLowerCase()),
    ...?curated,
  };
  final list = found.toList()
    ..sort((a, b) {
      final pa = priority.contains(a) ? 0 : 1;
      final pb = priority.contains(b) ? 0 : 1;
      if (pa != pb) return pa.compareTo(pb);
      final ld = a.length.compareTo(b.length);
      return ld != 0 ? ld : a.compareTo(b);
    });
  return list.length > maxCount ? list.sublist(0, maxCount) : list;
}

Set<String> _extractStems(String word, Map<String, DictEntry> dict) {
  final stems = <String>{};

  void addStem(String s) {
    if (s.length >= 4) {
      stems.add(s);
    } else if (s.length == 3 && dict.containsKey(s)) {
      stems.add(s);
    }
  }

  // 剥前缀
  for (final p in _prefixes) {
    if (word.startsWith(p) && word.length - p.length >= 3) {
      final rest = word.substring(p.length);
      if (dict.containsKey(rest)) addStem(rest);
    }
  }

  // 剥后缀及常见拼写还原
  for (final s in _suffixes) {
    if (!word.endsWith(s) || word.length - s.length < 3) continue;
    final root = word.substring(0, word.length - s.length);
    addStem(root);
    addStem('${root}e');
    if (root.endsWith('i') && root.length >= 3) {
      addStem('${root.substring(0, root.length - 1)}y');
    }
    if (s == 'ability' || s == 'ibility') {
      addStem('${root}able');
      addStem('${root}ible');
    }
    if (s == 'ity' && root.endsWith('abil')) {
      addStem('${root.substring(0, root.length - 4)}able');
    }
    if (s == 'ity' && root.endsWith('ibil')) {
      addStem('${root.substring(0, root.length - 4)}ible');
    }
    if ((s == 'ance' || s == 'ence' || s == 'ancy' || s == 'ency') &&
        root.length >= 3) {
      addStem('${root}ant');
      addStem('${root}ent');
    }
    if (s == 'tion' && root.endsWith('a') && root.length >= 4) {
      addStem('${root}te');
    }
  }

  return stems;
}

Iterable<String> _expandFromStem(String stem) sync* {
  if (stem.length < 3) return;
  // 常见前缀派生
  for (final p in const ['un', 'in', 'im', 'dis', 're', 'en', 'non', 'over', 'under', 'mis']) {
    yield '$p$stem';
  }
  // 常见后缀派生
  for (final s in const [
    'ness', 'ment', 'ly', 'ful', 'less', 'able', 'ible', 'al', 'ial',
    'ic', 'ical', 'er', 'or', 'ist', 'ism', 'ity', 'ty', 'ive', 'ous',
    'tion', 'ation', 'sion', 'ance', 'ence', 'ize', 'ise', 'ify', 'en',
  ]) {
    yield '$stem$s';
  }
  // 哑音 e 脱落派生（如 create -> creation / creative, active -> activity）
  if (stem.endsWith('e') && stem.length >= 4) {
    final noE = stem.substring(0, stem.length - 1);
    for (final s in const ['ion', 'ation', 'ive', 'able', 'ible', 'al', 'ity', 'er', 'or', 'ist', 'ism', 'ize', 'ance', 'ence', 'ous', 'ly']) {
      yield '$noE$s';
    }
  }
  // -ble -> -bility / -bly（如 able -> ability / ably, possible -> possibility）
  if (stem.endsWith('ble') && stem.length >= 4) {
    final base = stem.substring(0, stem.length - 2); // ab / possib
    yield '${base}ility';
    yield '${base}y';
  }
  // 辅音 + y -> i 变形（如 happy -> happiness / happily, vary -> various / variety）
  if (stem.endsWith('y') && stem.length >= 4) {
    final noY = stem.substring(0, stem.length - 1);
    for (final s in const ['iness', 'ily', 'iful', 'ier', 'iest', 'ious', 'iety', 'ication', 'ial']) {
      yield '$noY$s';
    }
  }
  // -ant/-ent -> -ance/-ence
  if ((stem.endsWith('ant') || stem.endsWith('ent')) && stem.length >= 5) {
    final base = stem.substring(0, stem.length - 1);
    yield '${base}ce';
    yield '${base}cy';
  }
}

/// 从 AI 补全的「衍生词」自由文本里提取可跳转的词典单词。
List<String> extractClickableWordsFromAi(
  String aiText,
  String currentWord,
  Map<String, DictEntry> dict,
) {
  final lowerSelf = currentWord.toLowerCase();
  final seen = <String>{};
  final out = <String>[];
  for (final m in RegExp(r'[A-Za-z]{3,}').allMatches(aiText)) {
    final w = m.group(0)!.toLowerCase();
    if (w == lowerSelf || seen.contains(w)) continue;
    if (dict.containsKey(w)) {
      seen.add(w);
      out.add(w);
    }
  }
  return out;
}

/// 例句目标词高亮拆分：匹配目标词本体、词条记录的词形变化以及常见规则屈折，
/// 返回 (片段文本, 是否高亮) 列表，供 RichText 渲染。
List<(String, bool)> splitExampleByTarget(String sentence, DictEntry entry) {
  if (sentence.isEmpty) return const [];
  final targets = <String>{entry.word.toLowerCase()};
  for (final v in entry.forms.values) {
    final t = v.trim().toLowerCase();
    if (t.isNotEmpty) targets.add(t);
  }
  final w = entry.word.toLowerCase();
  // 补齐常见规则复数/时态/分词变形，避免词条 forms 漏记时高亮失败
  targets.addAll([
    '${w}s',
    '${w}es',
    '${w}ed',
    '${w}d',
    '${w}ing',
    '${w}er',
    '${w}est',
  ]);
  if (w.endsWith('e') && w.length >= 3) {
    final noE = w.substring(0, w.length - 1);
    targets.addAll(['${noE}ing', '${noE}ed', '${noE}er', '${noE}est']);
  }
  if (w.endsWith('y') && w.length >= 3) {
    final noY = w.substring(0, w.length - 1);
    targets.addAll(['${noY}ies', '${noY}ied', '${noY}ier', '${noY}iest']);
  }

  final spans = <(String, bool)>[];
  final wordRe = RegExp(r"[A-Za-z]+(?:'[A-Za-z]+)?");
  var cursor = 0;
  for (final m in wordRe.allMatches(sentence)) {
    final token = m.group(0)!;
    final clean = token.toLowerCase().replaceAll(RegExp(r"'s$"), '');
    if (targets.contains(token.toLowerCase()) || targets.contains(clean)) {
      if (m.start > cursor) {
        spans.add((sentence.substring(cursor, m.start), false));
      }
      spans.add((token, true));
      cursor = m.end;
    }
  }
  if (cursor < sentence.length) {
    spans.add((sentence.substring(cursor), false));
  }
  return spans.isEmpty ? [(sentence, false)] : spans;
}

/// 带词性与精简释义的衍生词条目（0.9.5）：统一以「单词 · 词性 · 核心释义」格式展示。
class DerivativeItem {
  final String word;
  final String pos;
  final String gloss;

  const DerivativeItem({
    required this.word,
    required this.pos,
    required this.gloss,
  });
}

String _normalizePos(String raw) {
  final p = raw.trim().toLowerCase();
  if (p == 'a.' || p == 'a') return 'adj.';
  if (p.isEmpty) return '';
  return p.endsWith('.') ? p : '$p.';
}

/// 从词条的 translation 与 pos 字段提取统一格式的「词性 + 核心中文释义」。
DerivativeItem buildDerivativeItem(DictEntry entry) {
  final lines = entry.translation
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  // 优先选不带 [计]/[医] 领域标签的首行释义
  String picked = '';
  for (final l in lines) {
    if (!l.startsWith('[')) {
      picked = l;
      break;
    }
  }
  if (picked.isEmpty && lines.isNotEmpty) {
    picked = lines.first.replaceFirst(RegExp(r'^\[[^\]]+\]\s*'), '');
  }

  String pos = '';
  String gloss = picked;

  final posMatch = RegExp(
    r'^(adj|adv|prep|conj|pron|interj|num|art|aux|vt|vi|v|n|a)\.\s*(.*)$',
    caseSensitive: false,
  ).firstMatch(picked);
  if (posMatch != null) {
    pos = _normalizePos(posMatch.group(1)!);
    gloss = posMatch.group(2)!.trim();
  } else if (entry.pos.isNotEmpty) {
    pos = _normalizePos(entry.pos.first);
  }

  // 截取前 3 个核心义项，去掉冗余空白，保持列表整齐克制
  final parts = gloss
      .split(RegExp(r'[,，;；]'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .take(3)
      .toList();
  final concise = parts.isNotEmpty ? parts.join('，') : gloss;

  return DerivativeItem(word: entry.word, pos: pos, gloss: concise);
}

/// 返回带词性与精简释义的离线同族衍生词列表。
List<DerivativeItem> resolveDerivativeItems(
  DictEntry entry,
  Map<String, DictEntry> dict, {
  int maxCount = 14,
}) {
  final words = resolveDerivatives(entry, dict, maxCount: maxCount);
  final out = <DerivativeItem>[];
  for (final w in words) {
    final e = dict[w];
    if (e != null) out.add(buildDerivativeItem(e));
  }
  return out;
}

/// 从 AI 补全的「衍生词」文本提取可跳转条目，并附上词典的词性与核心释义。
List<DerivativeItem> extractClickableDerivativeItemsFromAi(
  String aiText,
  String currentWord,
  Map<String, DictEntry> dict,
) {
  final words = extractClickableWordsFromAi(aiText, currentWord, dict);
  final out = <DerivativeItem>[];
  for (final w in words) {
    final e = dict[w];
    if (e != null) out.add(buildDerivativeItem(e));
  }
  return out;
}
