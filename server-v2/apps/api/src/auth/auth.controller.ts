import { Body, Controller, Get, HttpCode, HttpException, HttpStatus, Inject, Post, Req, Res } from "@nestjs/common";
import type { FastifyReply, FastifyRequest } from "fastify";
import { AuthService } from "./auth.service";

type LoginBody = { username?: unknown; password?: unknown };

@Controller("api/admin")
export class AuthController {
  constructor(@Inject(AuthService) private readonly auth: AuthService) {}

  @Post("login")
  @HttpCode(HttpStatus.OK)
  login(@Body() body: LoginBody, @Req() request: FastifyRequest, @Res({ passthrough: true }) reply: FastifyReply) {
    const username = typeof body?.username === "string" ? body.username : "";
    const password = typeof body?.password === "string" ? body.password : "";
    if (!username || !password) {
      throw new HttpException("请输入账号和密码", HttpStatus.BAD_REQUEST);
    }
    return this.auth.login(username, password, request.ip, reply);
  }

  @Get("session")
  session(@Req() request: FastifyRequest) {
    return this.auth.session(request);
  }

  @Post("logout")
  @HttpCode(HttpStatus.OK)
  logout(@Req() request: FastifyRequest, @Res({ passthrough: true }) reply: FastifyReply) {
    return this.auth.logout(request, reply);
  }
}
