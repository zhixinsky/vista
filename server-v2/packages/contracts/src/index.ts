export type HealthResponse = {
  ok: true;
};

export type ErrorBody = {
  detail: string;
};

export type AdminLoginRequest = {
  username: string;
  password: string;
};

export type AdminLoginResponse = {
  ok: true;
  csrf: string;
};

export type AdminSessionResponse = {
  admin: boolean;
  csrf?: string;
  user?: string;
};
