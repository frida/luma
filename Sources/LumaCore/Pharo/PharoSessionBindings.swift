enum PharoSessionBindings {
    static let source = """
        | session modules module functions function hook call instructions instruction blocks block pointer threads thread radare flags flag
          references reference trace traceInstruction |
        session := LumaSession.
        session compile: 'id
            ^ self at: #id'.
        session compile: 'pointerSize
            ^ (self at: #pointerSize) asNumber'.
        session compile: 'pointer: anAddress
            ^ LumaPointer in: self at: anAddress'.
        session compile: 'request: anArrayOfAssociations
            | request |
            request := anArrayOfAssociations asDictionary.
            request at: #session put: self id.
            ^ LumaHost request: request'.
        session compile: 'modules
            ^ LumaModules new
                setItems: ((self request: { #op -> ''modules'' }) collect: [ :each | LumaModule fromJSON: each in: self ]);
                yourself'.
        session compile: 'moduleNamed: aName
            ^ self modules items detect: [ :each | each name = aName ]'.
        session compile: 'moduleAt: anAddress
            ^ self modules items detect: [ :each | each contains: anAddress ]'.
        session compile: 'threads
            ^ LumaThreads new
                setItems: ((self request: { #op -> ''threads'' }) collect: [ :each | LumaThread fromJSON: each in: self ]);
                yourself'.
        session compile: 'resolve: aQuery scope: aScope
            ^ LumaFunctions new
                setItems: ((self request: { #op -> ''resolve''. #scope -> aScope. #query -> aQuery })
                    collect: [ :each | LumaFunction fromJSON: each in: self ]);
                yourself'.
        session compile: 'functionsNamed: aName
            ^ self resolve: aName scope: ''function'''.
        session compile: 'functionNamed: aName
            ^ (self functionsNamed: aName) items first'.
        session compile: 'symbolicate: anAddress
            ^ (self request: { #op -> ''symbolicate''. #addresses -> { anAddress } }) first'.
        session compile: 'rangeAt: anAddress
            ^ self request: { #op -> ''range_at''. #address -> anAddress }'.
        session compile: 'read: aCount at: anAddress
            ^ (self request: { #op -> ''read_memory''. #address -> anAddress. #count -> aCount }) base64Decoded'.
        session compile: 'write: aByteArray at: anAddress
            ^ self request: { #op -> ''write_memory''. #address -> anAddress. #bytes -> aByteArray base64Encoded }'.
        session compile: 'disassemble: aCount at: anAddress
            ^ self request: { #op -> ''disassemble''. #address -> anAddress. #count -> aCount }'.
        session compile: 'instructionAt: anAddress
            ^ LumaInstruction in: self at: (LumaPointer numberFrom: anAddress)'.
        session compile: 'instructionAnchoredTo: anAnchor
            ^ LumaInstruction in: self anchor: anAnchor'.
        session compile: 'functionAt: anAddress
            self analyzeAt: anAddress.
            ^ (self r2 json: ''afij'' at: anAddress)
                ifEmpty: [ nil ]
                ifNotEmpty: [ :found | LumaFunction fromRadare: found first in: self ]'.
        session compile: 'blockAt: anAddress
            ^ (self functionAt: anAddress) ifNotNil: [
                LumaBasicBlock in: self json: (self r2 json: ''afbij'' at: anAddress) first ]'.
        session compile: 'anchorsAt: someAddresses
            ^ self request: { #op -> ''anchors''. #addresses -> someAddresses asArray }'.
        session compile: 'addressOf: anAnchor
            ^ self request: { #op -> ''resolve_anchor''. #anchor -> anAnchor }'.
        session compile: 'analyzeAt: anAddress
            (self modules items detect: [ :each | each contains: anAddress ] ifNone: [ nil ]) ifNotNil: [ :found | found analyze ]'.
        session compile: 'r2
            ^ LumaRadare on: self'.
        session compile: 'r2: aCommand
            ^ self r2 cmd: aCommand'.
        session compile: 'evaluate: aJavaScriptSource
            ^ self request: { #op -> ''evaluate_js''. #source -> aJavaScriptSource }'.
        session compile: 'events
            ^ LumaProject fetchEvents: { #op -> ''events''. #limit -> 200. #session -> self id }'.
        session compile: 'onEvent: aBlock
            ^ LumaProject watch: { #op -> ''watch_events''. #session -> self id } do: aBlock'.
        session compile: 'gtModulesFor: aView
            <gtView>
            ^ aView columnedList
                title: ''Modules'';
                priority: 1;
                items: [ self modules items ];
                column: ''Name'' do: [ :column |
                    column
                        text: [ :each | each name ];
                        priority: 1;
                        minimumCharacters: 16 ];
                column: ''Base'' do: [ :column |
                    column
                        text: [ :each | each baseString ];
                        fitContent;
                        priority: 2 ];
                column: ''Size'' do: [ :column |
                    column
                        text: [ :each | each size printString ];
                        fitContent;
                        priority: 3 ]'.
        session compile: 'gtThreadsFor: aView
            <gtView>
            ^ aView columnedList
                title: ''Threads'';
                priority: 2;
                items: [ self threads items ];
                column: ''Id'' do: [ :column |
                    column
                        text: [ :each | each id printString ];
                        fitContent ];
                column: ''Name'' text: [ :each | each name ifNil: [ '''' ] ]'.
        session compile: 'gtEventsFor: aView
            <gtView>
            ^ aView columnedList
                title: ''Events'';
                priority: 3;
                items: [ self events items ];
                column: ''Time'' do: [ :column |
                    column
                        text: [ :each | each at: #timestamp ];
                        fitContent;
                        priority: 2 ];
                column: ''Event'' do: [ :column |
                    column
                        text: [ :each | each name ];
                        priority: 1;
                        minimumCharacters: 16 ]'.

        modules := LumaRecords << #LumaModules slots: {}; package: 'Luma'; install.
        modules compile: 'gtModulesFor: aView
            <gtView>
            ^ aView columnedList
                title: ''Modules'';
                items: [ items ];
                column: ''Name'' do: [ :column |
                    column
                        text: [ :each | each name ];
                        priority: 1;
                        minimumCharacters: 16 ];
                column: ''Base'' do: [ :column |
                    column
                        text: [ :each | each baseString ];
                        fitContent;
                        priority: 2 ];
                column: ''Size'' do: [ :column |
                    column
                        text: [ :each | each size printString ];
                        fitContent;
                        priority: 3 ]'.

        module := Object << #LumaModule slots: { #session. #name. #path. #base. #size }; package: 'Luma'; install.
        module class compile: 'fromJSON: aDictionary in: aSession
            ^ self new setSession: aSession json: aDictionary; yourself'.
        module compile: 'setSession: aSession json: aDictionary
            session := aSession.
            name := aDictionary at: ''name''.
            path := aDictionary at: ''path''.
            base := aDictionary at: ''base''.
            size := aDictionary at: ''size'''.
        module compile: 'session ^ session'.
        module compile: 'name ^ name'.
        module compile: 'path ^ path'.
        module compile: 'base ^ base'.
        module compile: 'size ^ size'.
        module compile: 'baseString
            ^ ''0x'' , (base printStringBase: 16) asLowercase'.
        module compile: 'contains: anAddress
            ^ anAddress between: base and: base + size - 1'.
        module compile: 'printOn: aStream
            aStream nextPutAll: name'.
        module compile: 'functions
            ^ LumaFunctions new
                setItems: ((session request: { #op -> ''module_functions''. #module -> name })
                    collect: [ :each | LumaFunction fromJSON: each in: session ]);
                yourself'.
        module compile: 'functionNamed: aName
            ^ self functions items detect: [ :each | each name = aName ]'.
        module compile: 'analyze
            session request: { #op -> ''analyze_module''. #module -> name }'.
        module compile: 'gtFunctionsFor: aView
            <gtView>
            ^ aView columnedList
                title: ''Functions'';
                priority: 1;
                items: [ self functions items ];
                column: ''Address'' do: [ :column |
                    column
                        text: [ :each | each addressString ];
                        fitContent;
                        priority: 2 ];
                column: ''Name'' do: [ :column |
                    column
                        text: [ :each | each name ];
                        priority: 1;
                        minimumCharacters: 16 ];
                column: ''Source'' do: [ :column |
                    column
                        text: [ :each | each detail ];
                        fitContent;
                        priority: 3 ]'.
        module compile: 'gtDetailsFor: aView
            <gtView>
            ^ aView columnedList
                title: ''Details'';
                priority: 2;
                items: [ {
                    ''Name'' -> name.
                    ''Path'' -> path.
                    ''Base'' -> self baseString.
                    ''Size'' -> size printString } ];
                column: ''Field'' do: [ :column |
                    column
                        text: [ :each | each key ];
                        fitContent ];
                column: ''Value'' text: [ :each | each value ]'.

        functions := LumaRecords << #LumaFunctions slots: {}; package: 'Luma'; install.
        functions compile: 'gtFunctionsFor: aView
            <gtView>
            ^ aView columnedList
                title: ''Functions'';
                items: [ items ];
                column: ''Address'' do: [ :column |
                    column
                        text: [ :each | each addressString ];
                        fitContent;
                        priority: 2 ];
                column: ''Name'' do: [ :column |
                    column
                        text: [ :each | each name ];
                        priority: 1;
                        minimumCharacters: 16 ];
                column: ''Detail'' do: [ :column |
                    column
                        text: [ :each | each detail ];
                        fitContent;
                        priority: 3 ]'.

        function := Object << #LumaFunction
            slots: { #session. #name. #address. #detail. #names. #arity. #captures };
            package: 'Luma';
            install.
        function class compile: 'fromJSON: aDictionary in: aSession
            ^ self new setSession: aSession json: aDictionary; yourself'.
        function class compile: 'fromRadare: aDictionary in: aSession
            ^ self
                fromJSON: {
                    ''name'' -> (aDictionary at: ''name'').
                    ''address'' -> (LumaPointer numberFrom: (aDictionary at: ''addr'')).
                    ''detail'' -> (aDictionary at: ''type'') } asDictionary
                in: aSession'.
        function compile: 'setSession: aSession json: aDictionary
            session := aSession.
            name := aDictionary at: ''name''.
            address := aDictionary at: ''address''.
            detail := aDictionary at: ''detail''.
            names := #().
            arity := 8.
            captures := Dictionary new'.
        function compile: 'session ^ session'.
        function compile: 'name ^ name'.
        function compile: 'address ^ address'.
        function compile: 'detail ^ detail'.
        function compile: 'arguments: aCollection
            names := aCollection collect: [ :each | each asString ].
            arity := names size'.
        function compile: 'names ^ names'.
        function compile: 'arity: aCount
            arity := aCount'.
        function compile: 'arity ^ arity'.
        function compile: 'capturing: aCollection
            captures := aCollection asDictionary'.
        function compile: 'captures ^ captures'.
        function compile: 'pointer
            ^ session pointer: address'.
        function compile: 'addressString
            ^ ''0x'' , (address printStringBase: 16) asLowercase'.
        function compile: 'printOn: aStream
            aStream nextPutAll: name; nextPutAll: '' @ ''; nextPutAll: self addressString'.
        function compile: 'module
            ^ session moduleAt: address'.
        function compile: 'disassembly
            ^ session disassemble: 64 at: address'.
        function compile: 'comments
            ^ (self disassembly collect: [ :each | (each at: ''address'') -> (each at: ''comment'') ]) asDictionary'.
        function compile: 'instructions
            session analyzeAt: address.
            ^ LumaInstructions new
                setItems: (LumaInstruction in: session ops: ((session r2 json: ''pdfj'' at: address) at: ''ops''));
                yourself'.
        function compile: 'blocks
            session analyzeAt: address.
            ^ LumaBasicBlocks new
                setItems: ((session r2 json: ''afbj'' at: address) collect: [ :each | LumaBasicBlock in: session json: each ]);
                yourself'.
        function compile: 'r2: aCommand
            ^ session r2 cmd: aCommand at: address'.
        function compile: 'decompile
            ^ session request: { #op -> ''decompile''. #address -> address }'.
        function compile: 'references
            ^ session r2 referencesTo: address'.
        function compile: 'onCall: aBlock
            ^ LumaHook on: self at: #enter do: aBlock'.
        function compile: 'onReturn: aBlock
            ^ LumaHook on: self at: #leave do: aBlock'.
        function compile: 'gtDisassemblyFor: aView
            <gtView>
            | comments |
            ^ aView columnedList
                title: ''Disassembly'';
                priority: 1;
                items: [ self instructions items ];
                column: ''Address'' do: [ :column |
                    column
                        text: [ :each | each addressString ];
                        fitContent;
                        priority: 2 ];
                column: ''Instruction'' do: [ :column |
                    column
                        text: [ :each | each text ];
                        fitContent;
                        priority: 1 ];
                column: ''Comment'' do: [ :column |
                    column
                        text: [ :each |
                            (comments ifNil: [ comments := self comments ]) at: each addressString ifAbsent: [ '''' ] ];
                        priority: 3 ];
                column: ''Bytes'' do: [ :column |
                    column
                        text: [ :each | each bytesString ];
                        fitContent;
                        priority: 4 ]'.
        function compile: 'gtDecompileFor: aView
            <gtView>
            ^ aView text
                title: ''Pseudo-C'';
                priority: 2;
                text: [ self decompile ]'.
        function compile: 'gtReferencesFor: aView
            <gtView>
            ^ aView columnedList
                title: ''References'';
                priority: 3;
                items: [ self references items ];
                column: ''From'' do: [ :column |
                    column
                        text: [ :each | each fromString ];
                        fitContent;
                        priority: 2 ];
                column: ''Kind'' do: [ :column |
                    column
                        text: [ :each | each kind ];
                        fitContent;
                        priority: 3 ];
                column: ''In'' do: [ :column |
                    column
                        text: [ :each | each functionName ];
                        priority: 1;
                        minimumCharacters: 24 ];
                column: ''Instruction'' do: [ :column |
                    column
                        text: [ :each | each opcode ];
                        fitContent;
                        priority: 4 ]'.
        function compile: 'gtBlocksFor: aView
            <gtView>
            ^ aView forward
                title: ''Blocks'';
                priority: 4;
                object: [ self blocks ];
                view: #gtBlocksFor:'.

        hook := LumaSubscription << #LumaHook
            slots: { #function. #tag. #cut };
            sharedVariables: { #Issued };
            package: 'Luma';
            install.
        hook class compile: 'on: aFunction at: aCut do: aBlock
            | tag watching |
            tag := self nextTag.
            watching := self
                subscribe: { #op -> ''watch_events''. #session -> aFunction session id. #hook -> tag } asDictionary
                do: [ :batch | batch do: [ :each |
                    aBlock value: (LumaCall on: aFunction json: ((LumaEvent fromJSON: each) message at: ''payload'')) ] ].
            watching setFunction: aFunction tag: tag cut: aCut.
            aFunction session evaluate: (self attachSourceFor: aFunction tag: tag at: aCut).
            ^ watching'.
        hook class compile: 'nextTag
            Issued := (Issued ifNil: [ 0 ]) + 1.
            ^ ''hook'' , Issued printString'.
        hook class compile: 'attachSourceFor: aFunction tag: aTag at: aCut
            | tag |
            tag := STONJSON toString: aTag.
            ^ String streamContents: [ :js |
                js nextPutAll: ''(globalThis.lumaHooks = globalThis.lumaHooks || {})['';
                    nextPutAll: tag;
                    nextPutAll: ''] = Interceptor.attach(ptr("'';
                    nextPutAll: aFunction addressString;
                    nextPutAll: ''"), { onEnter(args) { this.lumaArgs = '';
                    nextPutAll: (self argumentsSourceFor: aFunction);
                    nextPutAll: ''; this.lumaCaptured = '';
                    nextPutAll: (self capturesSourceFor: aFunction);
                    nextPutAll: ''; ''.
                aCut = #enter ifTrue: [ js nextPutAll: (self sendSourceFor: tag cut: aCut retval: ''null'') ].
                js nextPutAll: '' }''.
                aCut = #leave ifTrue: [
                    js nextPutAll: '', onLeave(retval) { '';
                        nextPutAll: (self sendSourceFor: tag cut: aCut retval: ''retval'');
                        nextPutAll: '' }'' ].
                js nextPutAll: '' });'' ]'.
        hook class compile: 'sendSourceFor: aTagLiteral cut: aCut retval: aRetvalSource
            ^ ''send({ hook: '' , aTagLiteral , '', cut: "'' , aCut , ''", thread: this.threadId, returnAddress: this.returnAddress, args: this.lumaArgs, captured: this.lumaCaptured, retval: '' , aRetvalSource , '' });'''.
        hook class compile: 'argumentsSourceFor: aFunction
            ^ String streamContents: [ :js |
                js nextPut: $[.
                1 to: aFunction arity do: [ :index |
                    index > 1 ifTrue: [ js nextPutAll: '', '' ].
                    js nextPutAll: ''args[''; print: index - 1; nextPut: $] ].
                js nextPut: $] ]'.
        hook class compile: 'capturesSourceFor: aFunction
            ^ String streamContents: [ :js |
                js nextPut: ${.
                aFunction captures keysAndValuesDo: [ :name :expression |
                    js nextPutAll: (STONJSON toString: name asString); nextPutAll: '': ''; nextPutAll: expression; nextPutAll: '', '' ].
                js nextPut: $} ]'.
        hook class compile: 'detachSourceFor: aTag
            ^ ''globalThis.lumaHooks["'' , aTag , ''"].detach(); delete globalThis.lumaHooks["'' , aTag , ''"];'''.
        hook compile: 'setFunction: aFunction tag: aTag cut: aCut
            function := aFunction.
            tag := aTag.
            cut := aCut'.
        hook compile: 'function ^ function'.
        hook compile: 'cut ^ cut'.
        hook compile: 'stop
            self isActive ifFalse: [ ^ self ].
            function session evaluate: (self class detachSourceFor: tag).
            super stop'.
        hook compile: 'printOn: aStream
            aStream nextPutAll: ''LumaHook(''; nextPutAll: function name; nextPutAll: '' ''; nextPutAll: cut; nextPut: $).
            self isActive ifFalse: [ aStream nextPutAll: '' stopped'' ].
            self error ifNotNil: [ :message | aStream nextPutAll: '': ''; nextPutAll: message ]'.

        call := Object << #LumaCall slots: { #function. #json }; package: 'Luma'; install.
        call class compile: 'on: aFunction json: aDictionary
            ^ self new setFunction: aFunction json: aDictionary; yourself'.
        call compile: 'setFunction: aFunction json: aDictionary
            function := aFunction.
            json := aDictionary'.
        call compile: 'function ^ function'.
        call compile: 'session ^ function session'.
        call compile: 'cut
            ^ (json at: ''cut'') asSymbol'.
        call compile: 'thread
            ^ json at: ''thread'''.
        call compile: 'returnAddress
            ^ function session pointer: (json at: ''returnAddress'')'.
        call compile: 'arguments
            ^ (json at: ''args'') collect: [ :each | function session pointer: each ]'.
        call compile: 'at: anIndex
            ^ function session pointer: ((json at: ''args'') at: anIndex)'.
        call compile: 'named: aName
            ^ self at: (function names indexOf: aName asString)'.
        call compile: 'captured
            ^ json at: ''captured'''.
        call compile: 'captured: aName
            ^ self captured at: aName asString'.
        call compile: 'retval
            ^ (json at: ''retval'') ifNotNil: [ :each | function session pointer: each ]'.
        call compile: 'nameOfArgument: anIndex
            ^ function names at: anIndex ifAbsent: [ anIndex printString ]'.
        call compile: 'printOn: aStream
            aStream nextPutAll: function name; nextPut: $(.
            self arguments doWithIndex: [ :each :index |
                index > 1 ifTrue: [ aStream nextPutAll: '', '' ].
                aStream print: each ].
            aStream nextPut: $).
            self retval ifNotNil: [ :result | aStream nextPutAll: '' -> ''; print: result ]'.
        call compile: 'gtArgumentsFor: aView
            <gtView>
            ^ aView columnedList
                title: ''Arguments'';
                priority: 1;
                items: [ self arguments ];
                column: ''Name'' do: [ :column |
                    column
                        text: [ :each | self nameOfArgument: (self arguments indexOf: each) ];
                        fitContent ];
                column: ''Value'' text: [ :each | each hex ]'.
        call compile: 'gtCapturedFor: aView
            <gtView>
            self captured isEmpty ifTrue: [ ^ aView ].
            ^ aView columnedList
                title: ''Captured'';
                priority: 2;
                items: [ self captured associations ];
                column: ''Name'' do: [ :column |
                    column
                        text: [ :each | each key ];
                        fitContent ];
                column: ''Value'' text: [ :each | each value printString ]'.
        call compile: 'gtCallFor: aView
            <gtView>
            ^ aView columnedList
                title: ''Call'';
                priority: 3;
                items: [ {
                    ''Function'' -> function printString.
                    ''Thread'' -> self thread printString.
                    ''Return address'' -> self returnAddress hex.
                    ''Returned'' -> (self retval ifNil: [ '''' ] ifNotNil: [ :result | result hex ]) } ];
                column: ''Field'' do: [ :column |
                    column
                        text: [ :each | each key ];
                        fitContent ];
                column: ''Value'' text: [ :each | each value ]'.

        instructions := LumaRecords << #LumaInstructions slots: {}; package: 'Luma'; install.
        instructions compile: 'gtInstructionsFor: aView
            <gtView>
            ^ aView columnedList
                title: ''Instructions'';
                items: [ items ];
                column: ''Address'' do: [ :column |
                    column
                        text: [ :each | each addressString ];
                        fitContent;
                        priority: 2 ];
                column: ''Instruction'' do: [ :column |
                    column
                        text: [ :each | each text ];
                        fitContent;
                        priority: 1 ];
                column: ''Bytes'' do: [ :column |
                    column
                        text: [ :each | each bytesString ];
                        fitContent;
                        priority: 3 ]'.

        instruction := Object << #LumaInstruction slots: { #session. #anchor. #address. #op }; package: 'Luma'; install.
        instruction class compile: 'in: aSession at: anAddress
            aSession analyzeAt: anAddress.
            ^ (self in: aSession ops: (aSession r2 json: ''pdj 1'' at: anAddress)) first'.
        instruction class compile: 'in: aSession anchor: anAnchor
            ^ self in: aSession at: ((aSession addressOf: anAnchor) ifNil: [
                LumaHostError signal: ''nothing in this session is at '' , (STONJSON toString: anAnchor) ])'.
        instruction class compile: 'in: aSession ops: someOps
            | anchors |
            anchors := aSession anchorsAt: (someOps collect: [ :each | LumaPointer numberFrom: (each at: ''addr'') ]).
            ^ someOps with: anchors collect: [ :op :anchor | self new setSession: aSession anchor: anchor op: op; yourself ]'.
        instruction compile: 'setSession: aSession anchor: anAnchor op: aDictionary
            session := aSession.
            anchor := anAnchor.
            op := aDictionary.
            address := LumaPointer numberFrom: (aDictionary at: ''addr'')'.
        instruction compile: 'session ^ session'.
        instruction compile: 'anchor ^ anchor'.
        instruction compile: 'address ^ address'.
        instruction compile: 'op ^ op'.
        instruction compile: 'pointer
            ^ session pointer: address'.
        instruction compile: 'addressString
            ^ self pointer hex'.
        instruction compile: 'size
            ^ op at: ''size'''.
        instruction compile: 'bytesString
            ^ op at: ''bytes'''.
        instruction compile: 'bytes
            ^ ByteArray readHexFrom: self bytesString'.
        instruction compile: 'text
            ^ op at: ''disasm'''.
        instruction compile: 'mnemonic
            ^ (op at: ''opcode'') substrings first'.
        instruction compile: 'operands
            ^ ((op at: ''opcode'') copyAfter: Character space) trimBoth'.
        instruction compile: 'type
            ^ op at: ''type'''.
        instruction compile: 'next
            ^ session instructionAt: address + self size'.
        instruction compile: 'previous
            ^ (LumaInstruction in: session ops: (session r2 json: ''pdj -1'' at: address)) first'.
        instruction compile: 'function
            ^ session functionAt: address'.
        instruction compile: 'block
            ^ session blockAt: address'.
        instruction compile: 'references
            ^ session r2 referencesTo: address'.
        instruction compile: 'surroundings
            ^ self function
                ifNil: [ LumaInstructions new setItems: { self }; yourself ]
                ifNotNil: [ :found | found instructions ]'.
        instruction compile: 'label
            ^ (session r2 cmd: ''fd'' at: address) trimBoth ifEmpty: [ self addressString ]'.
        instruction compile: 'printOn: aStream
            aStream nextPutAll: self label; nextPutAll: '': ''; nextPutAll: self text'.
        instruction compile: '= anObject
            ^ (anObject isKindOf: LumaInstruction)
                and: [ anObject session id = session id and: [ anObject anchor = anchor ] ]'.
        instruction compile: 'hash
            ^ session id hash bitXor: anchor hash'.
        instruction compile: 'gtDisassemblyFor: aView
            <gtView>
            ^ (LumaView new kindName: ''lumaDisassembly'')
                title: ''Disassembly'';
                priority: 1;
                text: [ session id , '':'' , self addressString ];
                yourself'.
        instruction compile: 'gtInstructionsFor: aView
            <gtView>
            ^ aView columnedList
                title: ''Instructions'';
                priority: 2;
                items: [ self surroundings items ];
                column: '''' do: [ :column |
                    column
                        text: [ :each | each = self ifTrue: [ ''▸'' ] ifFalse: [ '''' ] ];
                        fitContent;
                        priority: 1 ];
                column: ''Address'' do: [ :column |
                    column
                        text: [ :each | each addressString ];
                        fitContent;
                        priority: 2 ];
                column: ''Instruction'' do: [ :column |
                    column
                        text: [ :each | each text ];
                        fitContent;
                        priority: 1 ];
                column: ''Bytes'' do: [ :column |
                    column
                        text: [ :each | each bytesString ];
                        fitContent;
                        priority: 3 ]'.
        instruction compile: 'gtDecompileFor: aView
            <gtView>
            | function |
            function := self function.
            function ifNil: [ ^ aView ].
            ^ aView forward
                title: ''Pseudo-C'';
                priority: 3;
                object: [ function ];
                view: #gtDecompileFor:'.
        instruction compile: 'gtBytesFor: aView
            <gtView>
            ^ (LumaView new kindName: ''lumaBytes'')
                title: ''Bytes'';
                priority: 4;
                text: [ self addressString , '':'' , self bytes base64Encoded ];
                yourself'.
        instruction compile: 'gtReferencesFor: aView
            <gtView>
            ^ aView forward
                title: ''References'';
                priority: 5;
                object: [ self references ];
                view: #gtReferencesFor:'.

        blocks := LumaRecords << #LumaBasicBlocks slots: {}; package: 'Luma'; install.
        blocks compile: 'gtBlocksFor: aView
            <gtView>
            ^ aView columnedList
                title: ''Blocks'';
                items: [ items ];
                column: ''Address'' do: [ :column |
                    column
                        text: [ :each | each addressString ];
                        fitContent;
                        priority: 1 ];
                column: ''Size'' do: [ :column |
                    column
                        text: [ :each | each size printString ];
                        fitContent;
                        priority: 2 ];
                column: ''Instructions'' do: [ :column |
                    column
                        text: [ :each | each instructionCount printString ];
                        fitContent;
                        priority: 3 ]'.

        block := Object << #LumaBasicBlock slots: { #session. #address. #json }; package: 'Luma'; install.
        block class compile: 'in: aSession json: aDictionary
            ^ self new setSession: aSession json: aDictionary; yourself'.
        block compile: 'setSession: aSession json: aDictionary
            session := aSession.
            address := LumaPointer numberFrom: (aDictionary at: ''addr'').
            json := aDictionary'.
        block compile: 'session ^ session'.
        block compile: 'address ^ address'.
        block compile: 'size
            ^ json at: ''size'''.
        block compile: 'instructionCount
            ^ json at: ''ninstr'''.
        block compile: 'pointer
            ^ session pointer: address'.
        block compile: 'addressString
            ^ self pointer hex'.
        block compile: 'instructions
            ^ LumaInstructions new
                setItems: (LumaInstruction in: session ops: (session r2 json: ''pdj '' , self instructionCount printString at: address));
                yourself'.
        block compile: 'successors
            ^ LumaBasicBlocks new
                setItems: (self successorAddresses collect: [ :each | session blockAt: each ]);
                yourself'.
        block compile: 'successorAddresses
            ^ (#(''jump'' ''fail'') select: [ :each | json includesKey: each ])
                collect: [ :each | LumaPointer numberFrom: (json at: each) ]'.
        block compile: 'predecessors
            ^ LumaBasicBlocks new
                setItems: (self function blocks items select: [ :each | each successorAddresses includes: address ]);
                yourself'.
        block compile: 'function
            ^ session functionAt: address'.
        block compile: 'printOn: aStream
            aStream
                nextPutAll: (session r2 cmd: ''fd'' at: address) trimBoth;
                nextPutAll: '' (''; print: self instructionCount; nextPutAll: '' instructions)'''.
        block compile: '= anObject
            ^ (anObject isKindOf: LumaBasicBlock)
                and: [ anObject session id = session id and: [ anObject address = address ] ]'.
        block compile: 'hash
            ^ session id hash bitXor: address hash'.
        block compile: 'gtInstructionsFor: aView
            <gtView>
            ^ aView forward
                title: ''Instructions'';
                priority: 1;
                object: [ self instructions ];
                view: #gtInstructionsFor:'.
        block compile: 'gtSuccessorsFor: aView
            <gtView>
            ^ aView forward
                title: ''Successors'';
                priority: 2;
                object: [ self successors ];
                view: #gtBlocksFor:'.
        block compile: 'gtPredecessorsFor: aView
            <gtView>
            ^ aView forward
                title: ''Predecessors'';
                priority: 3;
                object: [ self predecessors ];
                view: #gtBlocksFor:'.

        pointer := Object << #LumaPointer slots: { #session. #address }; package: 'Luma'; install.
        pointer class compile: 'in: aSession at: anAddressOrHex
            ^ self new setSession: aSession address: (self numberFrom: anAddressOrHex); yourself'.
        pointer class compile: 'numberFrom: anObject
            anObject isString ifTrue: [
                ^ (anObject beginsWith: ''0x'')
                    ifTrue: [ Integer readFrom: (anObject allButFirst: 2) base: 16 ]
                    ifFalse: [ anObject asNumber ] ].
            (anObject isKindOf: LumaPointer) ifTrue: [ ^ anObject address ].
            ^ anObject'.
        pointer compile: 'setSession: aSession address: anAddress
            session := aSession.
            address := anAddress'.
        pointer compile: 'session ^ session'.
        pointer compile: 'address ^ address'.
        pointer compile: 'isNull
            ^ address = 0'.
        pointer compile: 'hex
            ^ ''0x'' , (address printStringBase: 16) asLowercase'.
        pointer compile: 'printOn: aStream
            aStream nextPutAll: self hex'.
        pointer compile: '= anObject
            ^ (anObject isKindOf: LumaPointer) and: [ anObject address = address ]'.
        pointer compile: 'hash
            ^ address hash'.
        pointer compile: '+ anOffset
            ^ LumaPointer in: session at: address + anOffset'.
        pointer compile: '- anOffset
            ^ LumaPointer in: session at: address - anOffset'.
        pointer compile: 'javaScript: aMessage
            ^ session evaluate: ''ptr("'' , self hex , ''").'' , aMessage'.
        pointer compile: 'readPointer
            ^ LumaPointer in: session at: (self javaScript: ''readPointer()'')'.
        pointer compile: 'readU8 ^ self javaScript: ''readU8()'''.
        pointer compile: 'readU16 ^ self javaScript: ''readU16()'''.
        pointer compile: 'readU32 ^ self javaScript: ''readU32()'''.
        pointer compile: 'readU64 ^ self javaScript: ''readU64()'''.
        pointer compile: 'readS8 ^ self javaScript: ''readS8()'''.
        pointer compile: 'readS16 ^ self javaScript: ''readS16()'''.
        pointer compile: 'readS32 ^ self javaScript: ''readS32()'''.
        pointer compile: 'readS64 ^ self javaScript: ''readS64()'''.
        pointer compile: 'readFloat ^ self javaScript: ''readFloat()'''.
        pointer compile: 'readDouble ^ self javaScript: ''readDouble()'''.
        pointer compile: 'readUtf8String ^ self javaScript: ''readUtf8String()'''.
        pointer compile: 'readUtf8String: aLength
            ^ self javaScript: ''readUtf8String('' , aLength printString , '')'''.
        pointer compile: 'readUtf16String ^ self javaScript: ''readUtf16String()'''.
        pointer compile: 'readCString ^ self javaScript: ''readCString()'''.
        pointer compile: 'read: aCount
            ^ session read: aCount at: address'.
        pointer compile: 'write: aByteArray
            session write: aByteArray at: address'.
        pointer compile: 'writeU8: aValue self javaScript: ''writeU8('' , aValue printString , '')'''.
        pointer compile: 'writeU16: aValue self javaScript: ''writeU16('' , aValue printString , '')'''.
        pointer compile: 'writeU32: aValue self javaScript: ''writeU32('' , aValue printString , '')'''.
        pointer compile: 'writeU64: aValue self javaScript: ''writeU64(uint64("'' , aValue printString , ''"))'''.
        pointer compile: 'writeS8: aValue self javaScript: ''writeS8('' , aValue printString , '')'''.
        pointer compile: 'writeS16: aValue self javaScript: ''writeS16('' , aValue printString , '')'''.
        pointer compile: 'writeS32: aValue self javaScript: ''writeS32('' , aValue printString , '')'''.
        pointer compile: 'writeS64: aValue self javaScript: ''writeS64(int64("'' , aValue printString , ''"))'''.
        pointer compile: 'writeFloat: aValue self javaScript: ''writeFloat('' , aValue asFloat printString , '')'''.
        pointer compile: 'writeDouble: aValue self javaScript: ''writeDouble('' , aValue asFloat printString , '')'''.
        pointer compile: 'writePointer: aPointer
            self javaScript: ''writePointer(ptr("'' , (LumaPointer in: session at: aPointer) hex , ''"))'''.
        pointer compile: 'writeUtf8String: aString
            self javaScript: ''writeUtf8String('' , (STONJSON toString: aString) , '')'''.
        pointer compile: 'decode: aTypeName using: aPattern
            ^ aPattern decode: aTypeName in: session at: address'.
        pointer compile: 'symbol
            ^ session symbolicate: address'.
        pointer compile: 'module
            ^ session moduleAt: address'.
        pointer compile: 'r2: aCommand
            ^ session r2 cmd: aCommand at: address'.
        pointer compile: 'references
            ^ session r2 referencesTo: address'.
        pointer compile: 'instruction
            ^ session instructionAt: address'.
        pointer compile: 'hexDump: aCount
            | bytes |
            bytes := self read: aCount.
            ^ String streamContents: [ :dump |
                0 to: aCount - 1 by: 16 do: [ :offset |
                    dump nextPutAll: (self + offset) hex; nextPutAll: ''  ''.
                    (bytes copyFrom: offset + 1 to: (offset + 16 min: aCount))
                        do: [ :byte | dump nextPutAll: (byte printStringBase: 16 length: 2 padded: true) asLowercase ]
                        separatedBy: [ dump space ].
                    dump lf ] ]'.
        pointer compile: 'gtSymbolFor: aView
            <gtView>
            | symbol |
            symbol := self symbol.
            symbol ifNil: [ ^ aView ].
            ^ aView columnedList
                title: ''Symbol'';
                priority: 1;
                items: [ symbol associations select: [ :each | each value notNil ] ];
                column: ''Field'' do: [ :column |
                    column
                        text: [ :each | each key ];
                        fitContent ];
                column: ''Value'' text: [ :each | each value printString ]'.
        pointer compile: 'gtBytesFor: aView
            <gtView>
            ^ (LumaView new kindName: ''lumaBytes'')
                title: ''Bytes'';
                priority: 2;
                text: [ self hex , '':'' , (self read: 256) base64Encoded ];
                yourself'.

        threads := LumaRecords << #LumaThreads slots: {}; package: 'Luma'; install.
        threads compile: 'gtThreadsFor: aView
            <gtView>
            ^ aView columnedList
                title: ''Threads'';
                items: [ items ];
                column: ''Id'' do: [ :column |
                    column
                        text: [ :each | each id printString ];
                        fitContent ];
                column: ''Name'' text: [ :each | each name ifNil: [ '''' ] ]'.

        thread := Object << #LumaThread slots: { #session. #id. #name. #entrypoint }; package: 'Luma'; install.
        thread class compile: 'fromJSON: aDictionary in: aSession
            ^ self new setSession: aSession json: aDictionary; yourself'.
        thread compile: 'setSession: aSession json: aDictionary
            session := aSession.
            id := aDictionary at: ''id''.
            name := aDictionary at: ''name''.
            entrypoint := aDictionary at: ''entrypoint'''.
        thread compile: 'session ^ session'.
        thread compile: 'id ^ id'.
        thread compile: 'name ^ name'.
        thread compile: 'entrypoint ^ entrypoint'.
        thread compile: 'printOn: aStream
            aStream nextPutAll: ''Thread ''; print: id.
            name ifNotNil: [ aStream space; nextPutAll: name ]'.
        thread compile: 'snapshot
            ^ session request: { #op -> ''thread_snapshot''. #thread -> id }'.
        thread compile: 'state
            ^ self snapshot at: ''state'''.
        thread compile: 'registers
            ^ ((self snapshot at: ''registers'') collect: [ :each |
                (each at: ''name'') -> (LumaPointer numberFrom: (each at: ''value'')) ]) asDictionary'.
        thread compile: 'register: aName
            ^ session pointer: (self registers at: aName asString)'.
        thread compile: 'programCounter
            ^ self register: (self registers keys detect: [ :each | #(''pc'' ''rip'' ''eip'') includes: each ])'.
        thread compile: 'stackPointer
            ^ self register: (self registers keys detect: [ :each | #(''sp'' ''rsp'' ''esp'') includes: each ])'.
        thread compile: 'backtrace
            ^ (session evaluate: ''Thread.backtrace(Process.findThreadById('' , id printString , '').context)'')
                collect: [ :each | session pointer: each ]'.
        thread compile: 'gtRegistersFor: aView
            <gtView>
            ^ aView columnedList
                title: ''Registers'';
                priority: 1;
                items: [ self snapshot at: ''registers'' ];
                column: ''Register'' do: [ :column |
                    column
                        text: [ :each | each at: ''name'' ];
                        fitContent ];
                column: ''Value'' text: [ :each | each at: ''value'' ]'.
        thread compile: 'gtBacktraceFor: aView
            <gtView>
            ^ aView columnedList
                title: ''Backtrace'';
                priority: 2;
                items: [ self backtrace ];
                column: ''Address'' do: [ :column |
                    column
                        text: [ :each | each hex ];
                        fitContent;
                        priority: 2 ];
                column: ''Symbol'' do: [ :column |
                    column
                        text: [ :each | each symbol ifNil: [ '''' ] ifNotNil: [ :found |
                            (found at: ''module'') , ''!'' , (found at: ''name'') ] ];
                        priority: 1;
                        minimumCharacters: 16 ]'.

        radare := Object << #LumaRadare slots: { #session }; package: 'Luma'; install.
        radare class compile: 'on: aSession
            ^ self new setSession: aSession; yourself'.
        radare compile: 'setSession: aSession
            session := aSession'.
        radare compile: 'session ^ session'.
        radare compile: 'cmd: aCommand
            ^ session request: { #op -> ''r2''. #command -> aCommand }'.
        radare compile: 'cmd: aCommand at: anAddress
            ^ self cmd: aCommand , '' @ '' , (session pointer: anAddress) hex'.
        radare compile: 'json: aCommand
            ^ STONJSON fromString: (self cmd: aCommand)'.
        radare compile: 'json: aCommand at: anAddress
            ^ STONJSON fromString: (self cmd: aCommand at: anAddress)'.
        radare compile: 'functions
            ^ LumaFunctions new
                setItems: ((self json: ''aflj'') collect: [ :each | LumaFunction fromRadare: each in: session ]);
                yourself'.
        radare compile: 'flags
            ^ LumaFlags new
                setItems: ((self json: ''fj'') collect: [ :each | LumaFlag fromJSON: each in: session ]);
                yourself'.
        radare compile: 'referencesTo: anAddress
            ^ LumaReferences new
                setItems: ((self json: ''axtj'' at: anAddress) collect: [ :each | LumaReference fromJSON: each in: session ]);
                yourself'.
        radare compile: 'printOn: aStream
            aStream nextPutAll: ''radare2 in ''; print: session'.
        radare compile: 'gtFunctionsFor: aView
            <gtView>
            ^ aView columnedList
                title: ''Functions'';
                priority: 1;
                items: [ self functions items ];
                column: ''Address'' do: [ :column |
                    column
                        text: [ :each | each addressString ];
                        fitContent;
                        priority: 2 ];
                column: ''Name'' do: [ :column |
                    column
                        text: [ :each | each name ];
                        priority: 1;
                        minimumCharacters: 16 ];
                column: ''Type'' do: [ :column |
                    column
                        text: [ :each | each detail ];
                        fitContent;
                        priority: 3 ]'.
        radare compile: 'gtFlagsFor: aView
            <gtView>
            ^ aView columnedList
                title: ''Flags'';
                priority: 2;
                items: [ self flags items ];
                column: ''Address'' do: [ :column |
                    column
                        text: [ :each | each addressString ];
                        fitContent;
                        priority: 2 ];
                column: ''Name'' do: [ :column |
                    column
                        text: [ :each | each name ];
                        priority: 1;
                        minimumCharacters: 16 ];
                column: ''Size'' do: [ :column |
                    column
                        text: [ :each | each size printString ];
                        fitContent;
                        priority: 3 ]'.

        flags := LumaRecords << #LumaFlags slots: {}; package: 'Luma'; install.
        flags compile: 'gtFlagsFor: aView
            <gtView>
            ^ aView columnedList
                title: ''Flags'';
                items: [ items ];
                column: ''Address'' do: [ :column |
                    column
                        text: [ :each | each addressString ];
                        fitContent;
                        priority: 2 ];
                column: ''Name'' do: [ :column |
                    column
                        text: [ :each | each name ];
                        priority: 1;
                        minimumCharacters: 16 ];
                column: ''Size'' do: [ :column |
                    column
                        text: [ :each | each size printString ];
                        fitContent;
                        priority: 3 ]'.

        flag := Object << #LumaFlag slots: { #session. #name. #address. #size }; package: 'Luma'; install.
        flag class compile: 'fromJSON: aDictionary in: aSession
            ^ self new setSession: aSession json: aDictionary; yourself'.
        flag compile: 'setSession: aSession json: aDictionary
            session := aSession.
            name := aDictionary at: ''name''.
            address := LumaPointer numberFrom: (aDictionary at: ''addr'').
            size := LumaPointer numberFrom: (aDictionary at: ''size'')'.
        flag compile: 'session ^ session'.
        flag compile: 'name ^ name'.
        flag compile: 'address ^ address'.
        flag compile: 'size ^ size'.
        flag compile: 'pointer
            ^ session pointer: address'.
        flag compile: 'addressString
            ^ self pointer hex'.
        flag compile: 'printOn: aStream
            aStream nextPutAll: name; nextPutAll: '' @ ''; nextPutAll: self addressString'.

        references := LumaRecords << #LumaReferences slots: {}; package: 'Luma'; install.
        references compile: 'gtReferencesFor: aView
            <gtView>
            ^ aView columnedList
                title: ''References'';
                items: [ items ];
                column: ''From'' do: [ :column |
                    column
                        text: [ :each | each fromString ];
                        fitContent;
                        priority: 2 ];
                column: ''Kind'' do: [ :column |
                    column
                        text: [ :each | each kind ];
                        fitContent;
                        priority: 3 ];
                column: ''In'' do: [ :column |
                    column
                        text: [ :each | each functionName ];
                        priority: 1;
                        minimumCharacters: 24 ];
                column: ''Instruction'' do: [ :column |
                    column
                        text: [ :each | each opcode ];
                        fitContent;
                        priority: 4 ]'.

        reference := Object << #LumaReference
            slots: { #session. #from. #kind. #functionName. #opcode };
            package: 'Luma';
            install.
        reference class compile: 'fromJSON: aDictionary in: aSession
            ^ self new setSession: aSession json: aDictionary; yourself'.
        reference compile: 'setSession: aSession json: aDictionary
            session := aSession.
            from := LumaPointer numberFrom: (aDictionary at: ''from'').
            kind := aDictionary at: ''type''.
            functionName := aDictionary at: ''fcn_name'' ifAbsent: [ aDictionary at: ''name'' ].
            opcode := aDictionary at: ''opcode'''.
        reference compile: 'session ^ session'.
        reference compile: 'from ^ from'.
        reference compile: 'kind ^ kind'.
        reference compile: 'functionName ^ functionName'.
        reference compile: 'opcode ^ opcode'.
        reference compile: 'pointer
            ^ session pointer: from'.
        reference compile: 'fromString
            ^ self pointer hex'.
        reference compile: 'printOn: aStream
            aStream nextPutAll: kind; nextPutAll: '' from ''; nextPutAll: self fromString; nextPutAll: '' in ''; nextPutAll: functionName'.

        session compile: 'traceWithID: anID
            ^ LumaTrace in: self id: anID'.
        trace := Object << #LumaTrace
            slots: { #session. #id };
            package: 'Luma';
            install.
        trace class compile: 'in: aSession id: anID
            ^ self new setSession: aSession id: anID; yourself'.
        trace compile: 'setSession: aSession id: anID
            session := aSession.
            id := anID'.
        trace compile: 'session ^ session'.
        trace compile: 'id ^ id'.
        trace compile: 'overview
            ^ session request: { #op -> ''trace_overview''. #trace -> id }'.
        trace compile: 'instructionAt: anAddress
            ^ LumaTraceInstruction in: self at: anAddress'.
        trace compile: 'printOn: aStream
            aStream nextPutAll: ''trace ''; nextPutAll: id'.
        trace compile: 'gtOverviewFor: aView
            <gtView>
            ^ aView text
                title: ''Overview'';
                priority: 1;
                text: [ self overview ]'.

        traceInstruction := Object << #LumaTraceInstruction
            slots: { #trace. #address };
            package: 'Luma';
            install.
        traceInstruction class compile: 'in: aTrace at: anAddress
            ^ self new setTrace: aTrace address: anAddress; yourself'.
        traceInstruction compile: 'setTrace: aTrace address: anAddress
            trace := aTrace.
            address := anAddress'.
        traceInstruction compile: 'trace ^ trace'.
        traceInstruction compile: 'address ^ address'.
        traceInstruction compile: 'session ^ trace session'.
        traceInstruction compile: 'pointer
            ^ self session pointer: address'.
        traceInstruction compile: 'overview
            ^ self session request: { #op -> ''trace_instruction_overview''. #trace -> trace id. #address -> address }'.
        traceInstruction compile: 'printOn: aStream
            aStream nextPutAll: self pointer hex; nextPutAll: '' in ''; print: trace'.
        traceInstruction compile: 'gtOverviewFor: aView
            <gtView>
            ^ aView text
                title: ''Overview'';
                priority: 1;
                text: [ self overview ]'.
        session
        """
}
