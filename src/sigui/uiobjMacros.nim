import std/[macros, strutils, sequtils]
import pkg/fusion/[astdsl]
import ./[uiobj, events, properties]
export events, properties


type
  BindingKind = enum
    bindProperty
    bindValue
    bindProc
    bindBody
  
  MkLayoutContext = object
    changableChild: NimNode
    changableChildCtor: NimNode
    changableChildUpdaters: NimNode


const
  IdentLike = {nnkIdent, nnkAccQuoted, nnkSym, nnkOpenSymChoice, nnkClosedSymChoice, nnkOpenSym}
  IdentExtractable = {nnkIdent, nnkAccQuoted, nnkSym, nnkOpenSymChoice, nnkClosedSymChoice, nnkOpenSym, nnkPostfix}


proc eqName(a: NimNode, b: string): bool =
  if a.kind notin IdentExtractable: false
  else: a.eqIdent(b)



proc bindingImpl*(
  obj: NimNode,
  target: NimNode,
  body: NimNode,
  init: bool,
  kind: BindingKind,
  ctor: NimNode = newEmptyNode()
): NimNode =
  ## connects update proc to every `x[]` property changed, and invokes update proc instantly
  ##
  ## .. code-block:: nim
  ##   type MyObj = ref object of Uiobj
  ##     c: Property[int]
  ##   
  ##   let obj = MyObj()
  ##   obj.binding c:
  ##     if config.csd[]: parent[].b else: 10[]
  ##
  ## converts to (roughly):
  ##
  ## .. code-block:: nim
  ##   block bindingBlock:
  ##     let o {.cursor.} = obj
  ##     proc updateC(this: MyObj) =
  ##       this.c[] = if config.csd[]: parent[].b else: 10[]
  ##
  ##     config.csd.changed.connectTo o: updateC(this)
  ##     parent.changed.connectTo o: updateC(this)
  ##     10.changed.connectTo o: updateC(this)  # yes, 10[] will considered property too
  ##     updateC(o)
  
  let updateProc = genSym(nskProc, "bindingUpdate")
  
  let objCursor =
    case kind
    of bindProperty, bindProc:
      genSym(nskLet, "objCursor")
    of bindValue, bindBody:
      obj

  let thisInProc = genSym(nskParam, "thisInProc")
  var alreadyBinded: seq[NimNode]

  proc impl(stmts: var seq[NimNode], body: NimNode) =
    if body in alreadyBinded:
      return
    
    elif (
      var exp: NimNode
      if body.kind == nnkCall and body.len == 2 and body[0].kind in {nnkSym, nnkIdent} and body[0].strVal == "[]":
        exp = body[1]
        true
      elif body.kind == nnkBracketExpr and body.len == 1:
        exp = body[0]
        true
      else: false
    ):
      stmts.add: buildAst(call):
        bindSym("connectTo")
        dotExpr(exp, ident "changed")
        objCursor
        call updateProc:
          case kind
          of bindProperty, bindProc:
            objCursor
          of bindValue, bindBody:
            discard
          
      alreadyBinded.add body
      impl(stmts, exp)
    
    else:
      if body.kind == nnkAsgn and body.len == 2 and body[0].kind == nnkBracketExpr and body[0].len == 1:
        # skip assigning to a property (rhs and inner part of lhs still can have property access though)
        impl(stmts, body[0][0])
        impl(stmts, body[1])
      else:
        for x in body:
          impl(stmts, x)
  
  result = buildAst(blockStmt):
    ident "bindingBlock"
    stmtList:
      case kind
      of bindProperty, bindProc:
        letSection:
          identDefs(objCursor, empty(), obj)
      of bindValue, bindBody:
        discard
      
      procDef updateProc:
        empty(); empty()

        formalParams:
          empty()
          case kind
          of bindProperty, bindProc:
            identDefs(thisInProc, obj.getType, empty())
          of bindValue, bindBody:
            discard
        
        empty(); empty()
        
        stmtList:
          case kind
          of bindProperty:
            asgn:
              bracketExpr dotExpr(thisInProc, target)
              if ctor.kind != nnkEmpty: ctor else: body
          of bindValue:
            asgn:
              target
              if ctor.kind != nnkEmpty: ctor else: body
          of bindProc:
            call:
              target
              thisInProc
              if ctor.kind != nnkEmpty: ctor else: body
          of bindBody:
            if ctor.kind != nnkEmpty: ctor else: body
      
      var stmts: seq[NimNode]
      (impl(stmts, body))
      for x in stmts: x

      if init:
        case kind
        of bindProperty, bindProc:
          call updateProc, objCursor
        of bindValue, bindBody:
          call updateProc



macro bindingProperty*(obj: EventHandler, target: untyped, body: typed, init: static bool = true): untyped =
  bindingImpl(obj, target, body, init, bindProperty)

macro bindingValue*(obj: EventHandler, target: untyped, body: typed, init: static bool = true): untyped =
  bindingImpl(obj, target, body, init, bindValue)

macro bindingProc*(obj: EventHandler, target: untyped, body: typed, init: static bool = true): untyped =
  bindingImpl(obj, target, body, init, bindProc)


macro bindingProperty*[T: HasEventHandler](obj: T, target: untyped, body: typed, init: static bool = true): untyped =
  bindingImpl(obj, target, body, init, bindProperty)

macro bindingValue*[T: HasEventHandler](obj: T, target: untyped, body: typed, init: static bool = true): untyped =
  bindingImpl(obj, target, body, init, bindValue)

macro bindingProc*[T: HasEventHandler](obj: T, target: untyped, body: typed, init: static bool = true): untyped =
  bindingImpl(obj, target, body, init, bindProc)


macro binding*(obj: EventHandler | HasEventHandler, body: untyped, init: static bool = true): untyped =
  result = bindingImpl(obj, nil, body, init, bindBody)


macro bindingChangableChild[T](obj: T, target: untyped, body: untyped, ctor: typed): untyped =
  bindingImpl(obj, target, body, true, bindValue, ctor)



proc makeLayoutTr(parent: NimNode, obj: NimNode, body: NimNode, c: MkLayoutContext): NimNode


proc trCtor(ctor: NimNode, body: NimNode): NimNode =
  result = ctor

  # - root
  if ctor.eqName "root":
    warning("adding root to itself causes recursion", ctor)
  
  # - this
  elif ctor.eqName "this":
    warning("adding this to itself causes recursion", ctor)
  
  # - parent
  elif ctor.eqName "parent":
    warning("adding parent to itself causes recursion", ctor)
  
  # - Component(w = 100, h := this.w[], centerIn parent)
  elif ctor.kind == nnkCall and ctor.len >= 1 and ctor[0].kind in IdentLike and (ctor.len == 1 or ctor[1].kind != nnkExprColonExpr):
    for x in ctor[1..^1]:
      # prop = val
      if x.kind == nnkExprEqExpr:
        body.add buildAst do:
          asgn(x[0], x[1])
      
      # centerIn parent
      elif x.kind in {nnkCall, nnkCommand}:
        body.add x.kind.newTree(@[x[0], ident("this")] & x[1..^1])
      
      # a := b
      elif x.kind in nnkCallKinds:
        body.add x.kind.newTree(x[0..^1])
      
      else:
        error("unexpected syntax", x)
    result = newCall(ident("new"), ctor[0])
  
  else:
    discard


proc isEmptyBody(n: NImNode): bool =
  n == nil or n.kind == nnkEmpty or (n.kind == nnkStmtList and n.len == 0)


proc trBody(res: var NimNode, body: NimNode) =
  res.expectKind nnkStmtList
  if body.isEmptyBody:
    discard
  elif body.kind == nnkStmtList:
    res.add body[0..^1]
  else:
    res.add body


proc trChangableChild(prop, ctor, body: NimNode, c: MkLayoutContext): NimNode =
  var updateBody = newStmtList()
  var updaters = newStmtList()

  let this = ident("this")
  let parent = ident("parent")
  let updateProc = genSym(nskProc, "updateProc")

  # (makeLayoutTr will call `initIfNeeded(this)` automatically)

  if not body.isEmptyBody:
    var c = c
    c.changableChild = prop
    c.changableChildCtor = ctor
    c.changableChildUpdaters = updaters
    updateBody.add makeLayoutTr(ident("parent"), ident("this"), body, c)
  
  updateBody.add quote do:
    markCompleted(`this`)

  let addingToParent =
    if ctor == nil:  # called by `+ accessor[]: body`, adding to parent is not needed
      newEmptyNode()
    else:
      quote do: `prop` = addChangableChild(`this`, `ctor`)

  result = quote do:
    block changableChildInit:
      `addingToParent`

      proc `updateProc`(`parent`: typeof(`this`), `this`: typeof(`prop`[])) =
        `updateBody`

      connect(
        `prop`.changed, `this`.eventHandler,
        proc() = `updateProc`(`this`, `prop`[])
      )

      emit(`prop`.changed)

      `updaters`


proc trFwd(body: NimNode, res: var seq[NimNode]) =
  for x in body:
    var unusedBody = newStmtList()

    # - ctor: body
    if x.kind == nnkPrefix and x.len == 3 and x[0].eqName("-"):
      trFwd(x[2] #[ body ]#, res)


    # - ctor as path.to.alias: body
    elif (
      x.kind == nnkInfix and x.len in 3..4 and x[0].eqName("as") and
      x[1].kind == nnkPrefix and x[1][0].eqName("-") and
      x[2].kind notin {nnkIdent, nnkAccQuoted, nnkSym}
    ):
      res.add nnkAsgn.newTree(
        x[2] #[ alias ]#,
        trCtor(x[1][1], unusedBody) #[ ctor ]#
      )

      if x.len == 4:
        trFwd(x[3] #[ body ]#, res)


    # - ctor as alias: body
    elif (
      x.kind == nnkInfix and x.len in 3..4 and x[0].eqName("as") and
      x[1].kind == nnkPrefix and x[1][0].eqName("-")
    ):
      res.add nnkLetSection.newTree(
        nnkIdentDefs.newTree(
          x[2] #[ alias ]#,
          newEmptyNode(),
          trCtor(x[1][1], unusedBody) #[ ctor ]#
        )
      )

      if x.len == 4:
        trFwd(x[3] #[ body ]#, res)



proc makeLayoutTrStmt(x: NimNode, c: MkLayoutContext): NimNode =
  result = buildAst stmtList:
    # - ctor: body
    if (
      x.kind == nnkPrefix and x.len in 2..3 and x[0].eqName("-")
    ):
      var body = newStmtList()
      var ctor = trCtor(x[1], body)
      let alias = genSym(nskLet, "unnamedObj")
      (trBody(body, if x.len == 2: nil else: x[2]))

      letSection:
        identDefs(alias, empty(), ctor)
      call(ident"addChild", ident "this", alias)
      
      if body.isEmptyBody:
        call(ident"initIfNeeded", alias)
        call(ident("markCompleted"), alias)
      else:
        makeLayoutTr(ident "this", alias, body, c)
        call(ident("markCompleted"), alias)


    # - ctor as alias: body
    elif (
      x.kind == nnkInfix and x.len in 3..4 and x[0].eqName("as") and
      x[1].kind == nnkPrefix and x[1][0].eqName("-")
    ):
      var body = newStmtList()
      discard trCtor(x[1][1], body)
      let alias = x[2]
      (trBody(body, if x.len == 3: nil else: x[3]))

      call(ident"addChild", ident "this", alias)
      
      if body.isEmptyBody:
        call(ident"initIfNeeded", alias)
        call(ident("markCompleted"), alias)
      else:
        makeLayoutTr(ident "this", alias, body, c)
        call(ident("markCompleted"), alias)


    # to --- ctor: body
    elif (
      x.kind == nnkInfix and x.len in 3..4 and x[0].eqName("---")
    ):
      var body = newStmtList()
      let to = x[1]
      var ctor = trCtor(x[2], body)
      (trBody(body, if x.len == 3: nil else: x[3]))
      trChangableChild(to, ctor, body, c)
    

    # --- ctor: body
    elif (
      x.kind == nnkPrefix and x.len == 3 and x[0].eqName("---")
    ):
      var body = newStmtList()
      var ctor = trCtor(x[1], body)
      let anonimusChangableChild = nskVar.genSym("anonimusChangableChild")
      (trBody(body, x[2]))

      # var `anonimusChangableChild`: ChangableChild[typeof(`ctor`)]
      varSection:
        identDefs:
          anonimusChangableChild
          bracketExpr:
            ident("ChangableChild")
            call(ident("typeof"), ctor)
          empty()

      trChangableChild(anonimusChangableChild, ctor, body, c)
    

    # todo: to --- {inline}: body
    # todo: --- {inline}: body

    # todo: > func(args)
    #       (as an alias for - this.func(args))

    # todo: explicit caputres with (a, b: someVal): body
    # todo:                        prop = binding (a, b: someVal): body
    # todo:                        (a, b: someVal) - ctor: body

    
    # <--- ctor: triggers
    elif (
      x.kind == nnkPrefix and x.len == 3 and x[0].eqName("<---")
    ):
      let ctor =
        if x[1].kind == nnkCurly and x[1].len == 1 and x[1][0].eqName("update"):
          # <--- {update}: triggers
          c.changableChildCtor
        else:
          x[1] #[ ctor ]#
      
      let triggers = x[2]
      
      if c.changableChild.kind == nnkEmpty:
        (error("Must be inside changable child", x))

      c.changableChildUpdaters.add buildAst do:
        call bindSym("bindingChangableChild"):
          ident "this"
          bracketExpr:
            c.changableChild
          triggers
          ctor

    
    # + accessor[]: body
    elif (
      x.kind == nnkPrefix and x.len in 2..3 and x[0].eqName("+") and x[1].kind == nnkBracketExpr and x[1].len == 1
    ):
      # connect to accessor.changed, then immediatly and each time accessor changed,
      # operate on object, accessed by `accessor`, with this/parent logic, without actually adding it to parent
      let accessor = x[1][0]
      trChangableChild(accessor, nil, (if x.len == 2: nil else: x[2]), c)


    # + accessor: body
    elif (
      x.kind == nnkPrefix and x.len in 2..3 and x[0].eqName("+")
    ):
      # operate on object, accessed by `accessor`, with this/parent logic, without actually adding it to parent
      let accessor = x[1]
      let alias = genSym(nskLet)
      letSection:
        identDefs(alias, empty(), accessor)
      
      if x.len == 2:
        call(ident"initIfNeeded", alias)
      else:
        let body = x[2]
        makeLayoutTr(ident "this", alias, body, c)
    

    # binding: body
    elif x.kind in {nnkCommand, nnkCall} and x.len == 2 and x[0].eqName("binding"):
      let body = x[1]
      nnkCall.newTree(bindSym("binding"), ident("this"), body)


    # prop := val
    # prop = binding: val
    elif (
      var name, val, eh: NimNode
      
      # prop := val
      if x.kind == nnkInfix and x.len == 3 and x[0].eqName(":="):
        name = x[1]
        val = x[2]
        eh = ident("this")
        true
      
      # prop = binding: val
      elif x.kind == nnkAsgn and x[1].kind in {nnkCommand, nnkCall} and x[1].len == 2 and x[1][0].eqName("binding"):
        name = x[0]
        val = x[1][1]
        eh = ident("this")
        true
      
      # prop = binding(eh): val
      elif x.kind == nnkAsgn and x[1].kind in {nnkCommand, nnkCall} and x[1].len == 3 and x[1][0].eqName("binding"):
        name = x[0]
        val = x[1][2]
        eh = x[1][1]
        true
      
      else: false
    ):
      if name.kind in {nnkIdent, nnkSym, nnkAccQuoted}:  # name should be resolved to this.name[]
        call bindSym("bindingValue"):
          eh
          bracketExpr:
            dotExpr(ident("this"), name)
          val
      else:  # name should be as is
        call bindSym("bindingValue"):
          eh
          name
          val
    

    # name = val
    elif (
      x.kind == nnkAsgn and x[0].kind in IdentLike
    ):
      # todo: add setters (`prop=`) for each property and unify syntax for procs, field and properties on this
      let name = x[0]
      let val = x[1]

      let asgnProperty = nnkAsgn.newTree(
        nnkBracketExpr.newTree(
          nnkDotExpr.newTree(ident("this"), name),
        ),
        val
      )

      var asgnField = nnkAsgn.newTree(
        nnkDotExpr.newTree(ident("this"), name),
        val
      )

      var asgnSimple = nnkAsgn.newTree(
        name,
        val
      )

      if name.kind in {nnkIdent, nnkSym, nnkAccQuoted}:
        if $name notin ["drawLayer", "layer", "top", "left", "bottom", "right", "centerX", "centerY"]:
          asgnField = buildAst stmtList:
            asgnField
            pragma:
              exprColonExpr:
                ident("warning")
                newLit("ambiguous assignment, use `this.field_name = ...` instead. The `property_name = ...` syntax is for properties on this")

        asgnSimple = buildAst stmtList:
          asgnSimple
          pragma:
            exprColonExpr:
              ident("warning")
              newLit("ambiguous assignment, use (var_name) = ... instead. The `property_name = ...` syntax is for properties on this")

      let selector = buildAst whenStmt:
        elifBranch call(bindSym("compiles"), asgnProperty.copy):
          asgnProperty
        elifBranch call(bindSym("compiles"), asgnField.copy):
          asgnField
        elifBranch call(bindSym("compiles"), asgnSimple.copy):
          asgnSimple
        Else:
          asgnProperty
      
      (asgnProperty.copyLineInfo(x))
      (asgnProperty[0].copyLineInfo(x))
      (asgnField.copyLineInfo(x))
      (asgnSimple.copyLineInfo(x))

      (selector[0][0].copyLineInfo(selector[0][0][0]))
      (selector[1][0].copyLineInfo(selector[1][0][0]))
      (selector[2][0].copyLineInfo(selector[2][0][0]))

      selector
  

    # for x in y: body
    elif x.kind == nnkForStmt:
      forStmt:
        for y in x[0..^2]:
          if y.kind == nnkPar and y.len == 1:
            y[0]
          else:
            y
        
        let fparams = buildAst formalParams:
          empty()
          for param in x[0..^3]:
            if param.kind in IdentLike:
              identDefs:
                param
                call:
                  ident("typeof")
                  param
                empty()
        
        let body = buildAst stmtList:
          var fwd: seq[NimNode]
          (trFwd(x[^1], fwd))
          for x in fwd: x
          makeLayoutTr(ident "parent", ident "this", x[^1], c)
        
        if fparams.len > 1:
          call:
            par:
              lambda:
                empty(); empty(); empty()
                fparams
                empty(); empty()
                body
            
            for param in x[0..^3]:
              if param.kind in IdentLike:
                param
        else:
          body


    # if x: body
    # when x: body
    elif x.kind in {nnkIfStmt, nnkWhenStmt}:
      var branches: seq[NimNode]
      for branch in x.children:
        # break
        let hasBreak = branch[^1].kind == nnkStmtList and branch[^1][0..^1].anyIt(it.kind == nnkBreakStmt and it.len == 1 and it[0].kind == nnkEmpty)
        
        branch[^1] = buildAst:
          stmtList:
            var fwd: seq[NimNode]
            (trFwd(branch[^1], fwd))
            for x in fwd: x
            makeLayoutTr(ident "parent", ident "this", branch[^1], c)
            if hasBreak: returnStmt(empty())
        branches.add branch
      
      x.kind.newTree(branches)


    # case x:
    # of y: body
    elif x.kind == nnkCaseStmt:
      caseStmt:
        x[0]

        for x in x[1..^1]:
          x[^1] = buildAst:
            stmtList:
              var fwd: seq[NimNode]
              (trFwd(x[^1], fwd))
              for x in fwd: x
              makeLayoutTr(ident "parent", ident "this", x[^1], c)
          x


    # on SignalType: body
    elif x.kind == nnkCommand and x.len == 3 and x[0].eqIdent("on") and x[1].kind in IdentLike and x[1].strVal[0].isUpperAscii:
      let signalType = x[1]
      let signalUntypedIdent = ident("signalUntyped")
      
      let body = nnkCall.newTree(
        bindSym("match", brOpen),
        signalUntypedIdent,
        signalType,
        x[2],
      )

      let connectCall = nnkCall.newTree(
        bindSym("connectTo"),
        nnkDotExpr.newTree(ident("this"), ident("gotSignal")),
        ident("this"),
        signalUntypedIdent,
        body,
      )
      (connectCall[0].copyLineInfo(x[0]))
      
      connectCall
    

    # on property[] == value: body
    elif x.kind == nnkCommand and x.len == 3 and x[0].eqIdent("on") and x[1].kind == nnkInfix and x[1][1].kind == nnkBracketExpr:
      let cond = x[1]
      let property = x[1][1]
      let body = x[2]

      let connectCall = nnkCall.newTree(
        bindSym("connectTo"),
        nnkDotExpr.newTree(property[0], ident("changed")),
        ident "this",
        nnkIfStmt.newTree(
          nnkElifBranch.newTree(
            cond,
            body,
          )
        )
      )
      (connectCall[0].copyLineInfo(x[0]))
      
      connectCall


    # on event: body
    elif x.kind == nnkCommand and x.len == 3 and x[0].eqIdent("on"):
      let event = x[1]
      let body = x[2]

      let connectCall = nnkCall.newTree(
        bindSym("connectTo"),
        event,
        ident "this",
        body
      )
      (connectCall[0].copyLineInfo(x[0]))
      
      connectCall


    # on event, varname: body
    elif x.kind == nnkCommand and x.len == 4 and x[0].eqIdent("on"):
      let event = x[1]
      let varname = x[2]
      let body = x[3]

      let connectCall = nnkCall.newTree(
        bindSym("connectTo"),
        event,
        varname,
        ident "this",
        body
      )
      (connectCall[0].copyLineInfo(x[0]))
      
      connectCall

    
    # capture a, b=c, ...: body
    # capture(a, b=c, ...): body
    elif x.kind in CallNodes and x.len >= 3 and x[0].eqIdent("capture"):
      var fwd: seq[NimNode]
      (trFwd(x[^1], fwd))
      x.kind.newTree(
        @[
          x[0],
          ident("parent"),
          ident("this"),
        ] &
        x[1..^2] &
        makeLayoutTr(ident("parent"), ident("this"), x[^1], c)
      )

    
    # break
    elif x.kind == nnkBreakStmt and x.len == 1 and x[0].kind == nnkEmpty:
      returnStmt: empty()
    

    else:
      x



proc makeLayoutTr(parent: NimNode, obj: NimNode, body: NimNode, c: MkLayoutContext): NimNode =
  let makeLayoutCaptureSym = genSym(nskProc, "makeLayoutCapture")
  makeLayoutCaptureSym.copyLineInfo(obj)

  result = buildAst stmtList:
    procDef:
      makeLayoutCaptureSym
      empty(); empty()
      formalParams:
        empty()
        identDefs(ident "parent", call(bindSym"typeof", parent), empty())
        identDefs(ident "this", call(bindSym"typeof", obj), empty())
      empty(); empty()
      
      stmtList:
        call ident("initIfNeeded"): ident "this"

        for x in body:
          makeLayoutTrStmt(x, c)

    call:
      makeLayoutCaptureSym
      parent
      obj



macro makeLayout*(obj: Uiobj, body: untyped) =
  ## tip: use a.makeLauyout(-soMeFuN()) instead of (let b = soMeFuN(); a.addChild(b); init b)
  ## 
  ## .. code-block:: nim
  ##   import sigui/uibase
  ##   
  ##   let a = UiRect.new
  ##   let b = UiRect.new
  ##   let c = UiRect.new
  ##   var ooo: ChangableChild[UiRect]
  ##   a.makeLayout:
  ##     - RectShadow(
  ##       radius: 7.5'f32.property,  # pre-initialization of properties (not recommended)
  ##       blurRadius: 10'f32.property,
  ##       color: color(0, 0, 0, 0.3).property
  ##     ) as shadowEffect
  ##   
  ##     - newUiRect():
  ##       this.fill(parent)
  ##       echo shadowEffect.radius
  ##       doassert parent.Uiobj == this.parent
  ##   
  ##       - ClipRect.new:
  ##         this.radius[] = 7.5
  ##         this.fill(parent, 10)
  ##         doassert root.Uiobj == this.parent.parent
  ##   
  ##         ooo --- UiRect.new:  # add changable child
  ##           this.fill(parent)
  ##   
  ##         - b
  ##         - UiRect.new
  ##   
  ##     - c:
  ##       this.fill(parent)
  result = buildAst blockStmt:
    genSym(nskLabel, "makeLayoutBlock")
    stmtList:
      letSection:
        identDefs(pragmaExpr(ident "root", pragma ident "used"), empty(), obj)
      var fwd: seq[NimNode]
      (trFwd(body, fwd))
      for x in fwd: x
      
      makeLayoutTr(
        nnkDotExpr.newTree(ident "root", ident "parent"),
        ident "root",
        if body.kind == nnkStmtList: body else: newStmtList(body),
        MkLayoutContext(
          changableChild: newEmptyNode(),
          changableChildCtor: newEmptyNode(),
          changableChildUpdaters: newStmtList(),
        )
      )


template makeLayoutInside*[T](res: var T, container: Uiobj, init: T, body: untyped) =
  res = init
  let obj = res
  addChild(container, obj)
  initIfNeeded(obj)
  makeLayout(obj, body)
  markCompleted(obj)

